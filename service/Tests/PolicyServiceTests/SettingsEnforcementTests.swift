import XCTest
import Foundation
import CryptoKit
import PolicyCore
import ProcessIdentityBoundary
import TrafficStats
@testable import PolicyService

/// The stored settings that the service now enforces, over real code-pinned anonymous XPC where a connection matters.
final class SettingsEnforcementTests: XCTestCase, @unchecked Sendable {
    private func expectFailure(_ expected: ServiceReplyError, _ body: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch let error as ServiceReplyError { XCTAssertEqual(error, expected, file: file, line: line) } catch {
            XCTFail("Unexpected \(error)", file: file, line: line)
        }
    }
    private func settings(_ security: String = "", monitor: String = "", profiles: String = "") -> String {
        #"{"schema":1,"settings":{"security":{\#(security)},"monitor":{\#(monitor)},"profiles":{\#(profiles)}}}"#
    }
    /// The service's own settings write (no connection involved), so a test can set a policy without being the administrator.
    private func apply(_ h: ServiceHarness, _ json: String) async throws {
        let current = await h.configuration.settings()
        _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: current.revision, data: Data(json.utf8)))
    }
    private func change(_ h: ServiceHarness, _ agent: NSXPCConnection, _ ops: [ConfigurationOperation]) async throws -> ConfigurationChangeResult {
        let revision = await h.configuration.revisions().revision
        let payload = try ConfigurationWire.encoder.encode(ConfigurationChange(expectedRevision: revision, operations: ops))
        return try await h.agentDecode(ConfigurationChangeResult.self, agent) { $0.updateConfiguration(payload: payload, withReply: $1) }
    }
    private var me: UInt32 { geteuid() }

    // MARK: parsing

    func testSettingsParseTheAppSchemaTheVendorFlatKeysAndDefaults() {
        let defaults = ServiceSettings(json: Data("{}".utf8))
        XCTAssertEqual(defaults, ServiceSettings())
        XCTAssertFalse(defaults.allowTerminalAccess)
        XCTAssertFalse(defaults.allowGUIScripting)
        XCTAssertFalse(defaults.allowGlobalRuleEditing)
        XCTAssertTrue(defaults.hideConnectionsFromOtherUsers)
        XCTAssertTrue(defaults.allowProfileSwitching)
        XCTAssertFalse(defaults.filterVerification)
        let app = ServiceSettings(
            json: Data(
                settings(
                    #""allowTerminalAccess":true,"allowGUIScripting":true,"allowGlobalRuleEditing":true,"hideConnectionsFromOtherUsers":false,"#
                        + #""filterVerification":true"#,
                    monitor: #""additionalLocalRanges":["203.0.113.0/24"," 198.51.100.7 ",""]"#,
                    profiles: #""automaticSwitching":true,"unknownNetwork":"activate","unknownNetworkProfileID":"p""#
                ).utf8))
        XCTAssertTrue(app.allowTerminalAccess && app.allowGUIScripting && app.allowGlobalRuleEditing && app.filterVerification && app.automaticProfileSwitching)
        XCTAssertFalse(app.hideConnectionsFromOtherUsers)
        XCTAssertEqual(app.additionalLocalRanges, ["203.0.113.0/24", "198.51.100.7"])
        XCTAssertEqual(app.unknownNetwork, "activate")
        XCTAssertEqual(app.unknownNetworkProfileID, "p")
        let flat = ServiceSettings(
            json: Data(
                (#"{"allowCommandLineAccess":true,"allowGUIScripting":true,"allowGlobalEditing":true,"respectMyPrivacy":false,"#
                    + #""networkFilterVerificationEnabled":true,"additionalLocalnetAddresses":["192.0.2.0/24"],"automaticProfileSwitchingEnabled":true}"#)
                    .utf8))
        XCTAssertTrue(
            flat.allowTerminalAccess && flat.allowGUIScripting && flat.allowGlobalRuleEditing && flat.filterVerification && flat.automaticProfileSwitching)
        XCTAssertFalse(flat.hideConnectionsFromOtherUsers)
        XCTAssertEqual(flat.additionalLocalRanges, ["192.0.2.0/24"])
        XCTAssertThrowsError(try ServiceSettings(json: Data(settings(monitor: #""additionalLocalRanges":["not-an-address"]"#).utf8)).validateRanges())
    }

    // MARK: global rule editing

    func testGlobalRulesNeedAnAdministratorUnlessGlobalEditingIsOn() async throws {
        // This process is a standard user here: the administrator list names somebody else.
        let h = try await ServiceHarness.make(rules: [Rule(id: "someone-else", action: .deny, destination: Destination(.ip, "192.0.2.9"))], writers: [me &+ 1])
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        var own = Rule(id: "mine", action: .allow, destination: Destination(.ip, "192.0.2.1"))
        own.userID = me
        let global = Rule(id: "global", action: .allow, destination: Destination(.ip, "192.0.2.2"))
        var foreign = Rule(id: "foreign", action: .allow, destination: Destination(.ip, "192.0.2.3"))
        foreign.userID = me &+ 5
        // Own rules: allowed. Everything global or somebody else's: unauthorized, as one all-or-nothing change.
        _ = try await change(h, agent, [.upsertRule(own)])
        await expectFailure(.unauthorized) { _ = try await self.change(h, agent, [.upsertRule(own), .upsertRule(global)]) }
        await expectFailure(.unauthorized) { _ = try await self.change(h, agent, [.upsertRule(foreign)]) }
        await expectFailure(.unauthorized) { _ = try await self.change(h, agent, [.deleteRule(id: "someone-else")]) }
        await expectFailure(.unauthorized) { _ = try await self.change(h, agent, [.setRuleEnabled(id: "someone-else", enabled: false)]) }
        await expectFailure(.unauthorized) { _ = try await self.change(h, agent, [.setOperationMode(.silentDeny)]) }
        await expectFailure(.unauthorized) { _ = try await self.change(h, agent, [.upsertProfile(Profile(id: "p", name: "P"))]) }
        var grouped = own
        grouped.id = "grouped"
        grouped.groupID = "g"
        await expectFailure(.unauthorized) { _ = try await self.change(h, agent, [.upsertGroup(RuleGroup(id: "g")), .upsertRule(grouped)]) }
        var snapshot = await h.configuration.snapshot()
        XCTAssertEqual(Set(snapshot.configuration.policy.rules.map(\.id)), ["someone-else", "mine"], "refused changes left no trace")
        _ = try await change(h, agent, [.setRuleEnabled(id: "mine", enabled: false), .deleteRule(id: "mine")])
        // Settings are machine wide: a standard user cannot change them.
        let payload = try ConfigurationWire.encoder.encode(SettingsChange(expectedRevision: 0, data: Data(settings(#""allowGlobalRuleEditing":true"#).utf8)))
        await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.updateSettings(payload: payload, withReply: $1) } }
        // An administrator turned "Allow Global Rule Editing" on: global rules may be edited by anyone, other users' rules and the rest still may not.
        try await apply(h, settings(#""allowGlobalRuleEditing":true"#))
        _ = try await change(h, agent, [.upsertRule(global)])
        _ = try await change(h, agent, [.deleteRule(id: "someone-else")])  // no owner: a global rule
        await expectFailure(.unauthorized) { _ = try await self.change(h, agent, [.upsertRule(foreign)]) }
        await expectFailure(.unauthorized) { _ = try await self.change(h, agent, [.setOperationMode(.silentDeny)]) }
        _ = try await change(h, agent, [.upsertGroup(RuleGroup(id: "g"))])
        snapshot = await h.configuration.snapshot()
        XCTAssertEqual(Set(snapshot.configuration.policy.rules.map(\.id)), ["global"])
        await h.shutdown()
    }

    func testAnAdministratorMayEditGlobalRulesWhateverTheSetting() async throws {
        let h = try await ServiceHarness.make(writers: [me])
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        try await apply(h, settings(#""allowGlobalRuleEditing":false"#))
        let result = try await change(
            h, agent, [.upsertRule(Rule(id: "global", action: .deny, destination: Destination(.ip, "192.0.2.2"))), .setOperationMode(.silentAllow)])
        XCTAssertEqual(result.effectiveMode, .silentAllow)
        let payload = try ConfigurationWire.encoder.encode(SettingsChange(expectedRevision: 1, data: Data(settings(#""allowGlobalRuleEditing":true"#).utf8)))
        _ = try await h.agentCall(agent) { $0.updateSettings(payload: payload, withReply: $1) }
        await h.shutdown()
    }

    func testAPromptRuleForEveryoneNeedsTheSameRightsAsAnyGlobalRule() async throws {
        let h = try await ServiceHarness.make(writers: [me &+ 1])
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        _ = try await h.admit(provider, address: "192.0.2.41")
        let prompt = try await h.prompts(agent).first!
        func send(_ rule: Rule?) async throws -> PromptReplyResult {
            let payload = try ConfigurationWire.encoder.encode(PromptReply(token: prompt.token, action: .allow, rule: rule))
            return try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: payload, withReply: $1) }
        }
        let global = Rule(id: "from-alert", action: .allow, destination: Destination(.ip, "192.0.2.41"))
        await expectFailure(.unauthorized) { _ = try await send(global) }
        var own = global
        own.userID = me
        let answered = try await send(own)
        XCTAssertTrue(answered.ruleStored)
        await h.shutdown()
    }

    // MARK: terminal and GUI scripting

    func testWritesFromTerminalAndScriptingOriginsNeedTheirSetting() async throws {
        for (origin, allowKey) in [(ClientOrigin.terminal, "allowTerminalAccess"), (ClientOrigin.guiScripting, "allowGUIScripting")] {
            let h = try await ServiceHarness.make(origin: origin)
            let agent = h.connectAgent()
            let rule = Rule(id: "r", action: .allow, destination: Destination(.ip, "192.0.2.1"))
            // Reads are fine; every kind of write is refused while the setting is off.
            let revisions = try await h.agentDecode(ConfigurationRevisions.self, agent) { $0.configurationRevisions(withReply: $1) }
            XCTAssertEqual(revisions.revision, 1)
            await expectFailure(.unauthorized) { _ = try await self.change(h, agent, [.upsertRule(rule)]) }
            let settingsPayload = try ConfigurationWire.encoder.encode(SettingsChange(expectedRevision: 0, data: Data("{}".utf8)))
            await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.updateSettings(payload: settingsPayload, withReply: $1) } }
            let profilePayload = try ConfigurationWire.encoder.encode(ActiveProfileChange(profileID: nil))
            await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.setActiveProfile(payload: profilePayload, withReply: $1) } }
            // The other origin's setting does not help.
            let other = allowKey == "allowTerminalAccess" ? "allowGUIScripting" : "allowTerminalAccess"
            try await apply(h, settings("\"\(other)\":true"))
            await expectFailure(.unauthorized) { _ = try await self.change(h, agent, [.upsertRule(rule)]) }
            try await apply(h, settings("\"\(allowKey)\":true"))
            _ = try await change(h, agent, [.upsertRule(rule)])
            await h.shutdown()
        }
    }

    func testAnswersWithoutARuleAreNotWritesAndStayAvailableToTerminalClients() async throws {
        let h = try await ServiceHarness.make(origin: .terminal)
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        _ = try await h.admit(provider, address: "192.0.2.50")
        let prompt = try await h.prompts(agent).first!
        let rule = Rule(id: "x", action: .allow, destination: Destination(.ip, "192.0.2.50"))
        let withRule = try ConfigurationWire.encoder.encode(PromptReply(token: prompt.token, action: .allow, rule: rule))
        await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.respondWithRule(payload: withRule, withReply: $1) } }
        let bare = try ConfigurationWire.encoder.encode(PromptReply(token: prompt.token, action: .deny))
        let result = try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: bare, withReply: $1) }
        XCTAssertEqual(result.decision.action, .deny)
        await h.shutdown()
    }

    func testProcessAncestryClassifierFindsTerminalsAndScriptingHostsInTheParentChain() {
        let table: [Int32: ProcessAncestryClassifier.Entry] = [
            100: .init(path: "/usr/local/bin/oc-tool", parent: 90),
            90: .init(path: "/bin/zsh", parent: 80),
            80: .init(path: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", parent: 1),
            200: .init(path: "/Applications/OpenConnection.app/Contents/MacOS/OpenConnection", parent: 1),
            300: .init(path: "/usr/local/bin/oc-tool", parent: 301), 301: .init(path: "/usr/bin/osascript", parent: 1),
            400: .init(path: "/usr/local/bin/oc-tool", parent: 401), 401: .init(path: "/Applications/iTerm.app/Contents/MacOS/iTerm2", parent: 1),
            500: .init(path: "/bin/a", parent: 501), 501: .init(path: "/bin/b", parent: 500)  // a cycle must end
        ]
        let classifier = ProcessAncestryClassifier(lookup: { table[$0] })
        XCTAssertEqual(classifier.origin(ofProcess: 100), .terminal)
        XCTAssertEqual(classifier.origin(ofProcess: 200), .direct)
        XCTAssertEqual(classifier.origin(ofProcess: 300), .guiScripting)
        XCTAssertEqual(classifier.origin(ofProcess: 400), .terminal)
        XCTAssertEqual(classifier.origin(ofProcess: 500), .direct)
        XCTAssertEqual(classifier.origin(ofProcess: 9999), .direct, "an unknown process is not a terminal")
        // The real process table: this test process has a path and a parent.
        let me = ProcessAncestryClassifier.systemLookup(getpid())
        XCTAssertNotNil(me?.path)
        XCTAssertGreaterThan(me?.parent ?? 0, 0)
    }

    // MARK: hide connections from other users

    func testOtherUsersConnectionsAreHiddenUnlessAnAdministratorMayAndTheSettingIsOff() async throws {
        let clock = MutableClock()
        let h = try await ServiceHarness.make(clock: clock.clock)
        defer { Task { await h.shutdown() } }
        func event(_ id: String, user: UInt32, host: String) -> DecisionEvent {
            var flow = Flow(
                id: id, process: ProcessIdentity(path: "/usr/bin/curl"), userID: user, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1",
                remotePort: 443, verifiedHostnames: [host])
            flow.loginSessionID = "s"
            return DecisionEvent(
                flow: flow, decision: ServiceDecision(flowID: id, action: .allow, ruleID: nil, reason: "t", hideFromMonitor: false), source: .policy, at: Date()
            )
        }
        h.hub.decisionMade(event(UUID().uuidString, user: me, host: "mine.example.com"))
        h.hub.decisionMade(event(UUID().uuidString, user: me &+ 1, host: "theirs.example.com"))
        await h.hub.drain()
        let agent = h.connectAgent()
        func hosts(_ others: Bool?) async throws -> [String] {
            var query = TrafficConnectionsQuery()
            query.includeOtherUsers = others
            let payload = try ConfigurationWire.encoder.encode(query)
            let rows = try await h.agentDecode([TrafficConnectionRow].self, agent) { $0.trafficConnections(payload: payload, withReply: $1) }
            XCTAssertTrue(rows.allSatisfy { $0.userID != nil })
            return rows.compactMap(\.host).sorted()
        }
        let own = try await hosts(nil)
        let asked = try await hosts(true)
        XCTAssertEqual(own, ["mine.example.com"])
        XCTAssertEqual(asked, ["mine.example.com"], "the default setting hides connections from other users")
        try await apply(h, settings(#""hideConnectionsFromOtherUsers":false"#))
        let everyone = try await hosts(true)
        let stillOwn = try await hosts(false)
        XCTAssertEqual(everyone, ["mine.example.com", "theirs.example.com"])
        XCTAssertEqual(stillOwn, ["mine.example.com"])
        await h.shutdown()
        // A standard user never sees other users' connections, whatever the setting says.
        let standard = try await ServiceHarness.make(writers: [me &+ 9], clock: clock.clock)
        standard.hub.decisionMade(event(UUID().uuidString, user: me, host: "mine.example.com"))
        standard.hub.decisionMade(event(UUID().uuidString, user: me &+ 1, host: "theirs.example.com"))
        await standard.hub.drain()
        try await apply(standard, settings(#""hideConnectionsFromOtherUsers":false"#))
        var query = TrafficConnectionsQuery()
        query.includeOtherUsers = true
        let payload = try ConfigurationWire.encoder.encode(query)
        let connection = standard.connectAgent()
        let rows = try await standard.agentDecode([TrafficConnectionRow].self, connection) { $0.trafficConnections(payload: payload, withReply: $1) }
        XCTAssertEqual(rows.compactMap(\.host), ["mine.example.com"])
        await standard.shutdown()
    }

    // MARK: filter verification

    func testFilterVerificationFlagsMismatchesBetweenReportsAndDecisions() async throws {
        let allow = Rule(id: "allow-1", action: .allow, destination: Destination(.ip, "192.0.2.10"))
        let deny = Rule(id: "deny-1", action: .deny, destination: Destination(.ip, "192.0.2.20"))
        let h = try await ServiceHarness.make(rules: [allow, deny])
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        let recorder = ChangeRecorder()
        let watcher = h.connectAgent(receiver: recorder)
        _ = try await h.agentCall(watcher) { $0.subscribeToChanges(withReply: $1) }
        func status() async throws -> FilterVerificationStatus {
            try await h.agentDecode(FilterVerificationStatus.self, agent) { $0.filterVerification(withReply: $1) }
        }
        let allowed = try await h.admit(provider, address: "192.0.2.10")
        let denied = try await h.admit(provider, address: "192.0.2.20")
        // Off by default: reports are handled as before and nothing is counted.
        var accepted = try await h.report(provider, id: allowed.id, disposition: .allow, sequence: 1, sent: 1, received: 1)
        XCTAssertTrue(accepted)
        var current = try await status()
        XCTAssertFalse(current.enabled)
        XCTAssertEqual(current.reportsChecked, 0)
        XCTAssertEqual(current.mismatchCount, 0)
        try await apply(h, settings(#""filterVerification":true"#))
        current = try await status()
        XCTAssertTrue(current.enabled)
        // A matching report is checked and fine.
        accepted = try await h.report(provider, id: allowed.id, disposition: .allow, sequence: 2, sent: 2, received: 2)
        XCTAssertTrue(accepted)
        current = try await status()
        XCTAssertEqual(current.reportsChecked, 1)
        XCTAssertEqual(current.mismatchCount, 0)
        // The provider says it allowed a flow the service denied: refused as before, and now flagged.
        accepted = try await h.report(provider, id: denied.id, disposition: .allow, sequence: 1, sent: 1, received: 0)
        XCTAssertFalse(accepted)
        // It says it denied a flow the service allowed: accepted (a fallback is legal), flagged once even when repeated.
        accepted = try await h.report(provider, id: allowed.id, disposition: .deny, sequence: 3, sent: 2, received: 2)
        XCTAssertFalse(accepted, "the first reported disposition of a flow is immutable")
        accepted = try await h.report(provider, id: denied.id, disposition: .deny, sequence: 2, sent: 0, received: 0)
        XCTAssertTrue(accepted)
        // A flow this connection never admitted.
        accepted = try await h.report(provider, id: UUID(), disposition: .allow, sequence: 1, sent: 1, received: 1)
        XCTAssertFalse(accepted)
        current = try await status()
        let kinds = current.recent.map(\.kind)
        XCTAssertTrue(kinds.contains(.allowedWithoutAllowDecision))
        XCTAssertTrue(kinds.contains(.unknownFlow))
        XCTAssertTrue(kinds.contains(.deniedAllowedFlow), "a deny report for an allowed flow is flagged even though it is refused as a changed disposition")
        XCTAssertEqual(current.mismatchCount, 3)
        XCTAssertEqual(current.recent.first { $0.kind == .allowedWithoutAllowDecision }?.decided, .deny)
        let pushed = await waitUntil { recorder.contains(.filterVerification) }
        XCTAssertTrue(pushed)
        XCTAssertGreaterThanOrEqual(recorder.received.last?.state?.filterMismatchCount ?? 0, 1)
        // Switching it off stops the counting.
        try await apply(h, settings(#""filterVerification":false"#))
        _ = try await h.report(provider, id: UUID(), disposition: .allow, sequence: 1, sent: 1, received: 1)
        let after = try await status()
        XCTAssertFalse(after.enabled)
        XCTAssertEqual(after.mismatchCount, 3)
        await h.shutdown()
    }

    // MARK: additional local network ranges

    func testAdditionalLocalRangesFeedTheLocalNetworkAddressSet() async throws {
        let rule = Rule(id: "deny-local", action: .deny, destination: Destination(.localNetwork))
        let h = try await ServiceHarness.make(rules: [rule])
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        // 203.0.113.0/24 is not part of the built-in local network: the flow asks.
        let before = try await h.admit(provider, address: "203.0.113.5")
        XCTAssertEqual(before.evaluation.state, .pending)
        // A built-in local address is decided by the rule.
        let builtin = try await h.admit(provider, address: "192.168.7.7")
        XCTAssertEqual(builtin.evaluation.decision?.action, .deny)
        // An invalid range is refused when the settings are saved, and nothing changes.
        let bad = try ConfigurationWire.encoder.encode(
            SettingsChange(expectedRevision: 0, data: Data(settings(monitor: #""additionalLocalRanges":["203.0.113.0/99"]"#).utf8)))
        await expectFailure(.invalid("Invalid additional local network range")) {
            _ = try await h.agentCall(agent) { $0.updateSettings(payload: bad, withReply: $1) }
        }
        let nothing = try await h.agentDecode(SettingsSnapshot.self, agent) { $0.settings(withReply: $1) }
        XCTAssertEqual(nothing.revision, 0)
        // Saving the range re-evaluates the waiting prompt with the new local-network set.
        let good = try ConfigurationWire.encoder.encode(
            SettingsChange(expectedRevision: 0, data: Data(settings(monitor: #""additionalLocalRanges":["203.0.113.0/24"]"#).utf8)))
        _ = try await h.agentCall(agent) { $0.updateSettings(payload: good, withReply: $1) }
        let resolved = try await h.providerCall(provider) { $0.poll(flowID: before.id.uuidString, withReply: $1) }
        let decided = try JSONDecoder().decode(ProviderEvaluation.self, from: resolved)
        XCTAssertEqual(decided.state, .decided)
        XCTAssertEqual(decided.decision?.action, .deny)
        XCTAssertEqual(decided.decision?.ruleID, "deny-local")
        // New flows use it, and it survives a later rule edit (the projection adds it every time).
        let after = try await h.admit(provider, address: "203.0.113.200")
        XCTAssertEqual(after.evaluation.decision?.ruleID, "deny-local")
        _ = try await change(h, agent, [.upsertRule(Rule(id: "other", action: .allow, destination: Destination(.ip, "198.51.100.1")))])
        let again = try await h.admit(provider, address: "203.0.113.201")
        XCTAssertEqual(again.evaluation.decision?.ruleID, "deny-local")
        // Removing the range takes it away again.
        let none = try ConfigurationWire.encoder.encode(SettingsChange(expectedRevision: 1, data: Data(settings().utf8)))
        _ = try await h.agentCall(agent) { $0.updateSettings(payload: none, withReply: $1) }
        let removed = try await h.admit(provider, address: "203.0.113.202")
        XCTAssertEqual(removed.evaluation.state, .pending)
        await h.shutdown()
    }

    func testSavedRangesAreInForceAfterARestart() async throws {
        let rule = Rule(id: "deny-local", action: .deny, destination: Destination(.localNetwork))
        let first = try await ServiceHarness.make(rules: [rule])
        try await apply(first, settings(monitor: #""additionalLocalRanges":["203.0.113.0/24"]"#))
        await first.shutdown(keepFiles: true)
        let second = try await ServiceHarness.make(directory: first.directory)
        defer { Task { await second.shutdown() } }
        let provider = second.connectProvider()
        let flow = try await second.admit(provider, address: "203.0.113.9")
        XCTAssertEqual(
            flow.evaluation.decision?.ruleID, "deny-local",
            "the host built its coordinator without the ranges; the configuration service applied them at startup")
        await second.shutdown()
    }
}
