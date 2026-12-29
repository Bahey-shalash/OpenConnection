import Clocks
import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import Testing
import TrafficStats

@testable import PolicyService

/// The stored settings the service enforces, over real code-pinned anonymous XPC where a connection matters.
extension ConfigurationServiceIntegrationTests {
    func settings(_ security: String = "", monitor: String = "", profiles: String = "") -> String {
        #"{"schema":1,"settings":{"security":{\#(security)},"monitor":{\#(monitor)},"profiles":{\#(profiles)}}}"#
    }

    /// The service's own settings write (no connection involved), so a test can set a policy without being the administrator.
    func apply(_ h: ServiceHarness, _ json: String) async throws {
        let current = await h.configuration.settings()
        _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: current.revision, data: Data(json.utf8)))
    }

    func change(_ h: ServiceHarness, _ agent: NSXPCConnection, _ ops: [ConfigurationOperation]) async throws -> ConfigurationChangeResult {
        let revision = await h.configuration.revisions().revision
        let payload = try WireCoding.encoder.encode(ConfigurationChange(expectedRevision: revision, operations: ops))
        return try await h.agentDecode(ConfigurationChangeResult.self, agent) { $0.updateConfiguration(payload: payload, withReply: $1) }
    }

    @Test("global rules need an administrator unless global editing is on")
    func globalRulesNeedAnAdministratorUnlessGlobalEditingIsOn() async throws {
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
        #expect(Set(snapshot.configuration.policy.rules.map(\.id)) == ["someone-else", "mine"], "refused changes left no trace")
        _ = try await change(h, agent, [.setRuleEnabled(id: "mine", enabled: false), .deleteRule(id: "mine")])
        // Settings are machine wide: a standard user cannot change them.
        let payload = try WireCoding.encoder.encode(SettingsChange(expectedRevision: 0, data: Data(settings(#""allowGlobalRuleEditing":true"#).utf8)))
        await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.updateSettings(payload: payload, withReply: $1) } }
        // An administrator turned "Allow Global Rule Editing" on: global rules may be edited by anyone, other users' rules and the rest still may not.
        try await apply(h, settings(#""allowGlobalRuleEditing":true"#))
        _ = try await change(h, agent, [.upsertRule(global)])
        _ = try await change(h, agent, [.deleteRule(id: "someone-else")])  // no owner: a global rule
        await expectFailure(.unauthorized) { _ = try await self.change(h, agent, [.upsertRule(foreign)]) }
        await expectFailure(.unauthorized) { _ = try await self.change(h, agent, [.setOperationMode(.silentDeny)]) }
        _ = try await change(h, agent, [.upsertGroup(RuleGroup(id: "g"))])
        snapshot = await h.configuration.snapshot()
        #expect(Set(snapshot.configuration.policy.rules.map(\.id)) == ["global"])
        await h.shutdown()
    }

    @Test("an administrator may edit global rules whatever the setting")
    func anAdministratorMayEditGlobalRulesWhateverTheSetting() async throws {
        let h = try await ServiceHarness.make(writers: [me])
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        try await apply(h, settings(#""allowGlobalRuleEditing":false"#))
        let result = try await change(
            h, agent, [.upsertRule(Rule(id: "global", action: .deny, destination: Destination(.ip, "192.0.2.2"))), .setOperationMode(.silentAllow)])
        #expect(result.effectiveMode == .silentAllow)
        let payload = try WireCoding.encoder.encode(SettingsChange(expectedRevision: 1, data: Data(settings(#""allowGlobalRuleEditing":true"#).utf8)))
        _ = try await h.agentCall(agent) { $0.updateSettings(payload: payload, withReply: $1) }
        await h.shutdown()
    }

    @Test(
        "a write from a terminal or a scripting origin needs its switch and a permission",
        arguments: [(ClientOrigin.terminal, "allowTerminalAccess"), (ClientOrigin.guiScripting, "allowGUIScripting")])
    func writesFromTerminalAndScriptingOriginsNeedTheirSetting(origin: ClientOrigin, allowKey: String) async throws {
        let h = try await ServiceHarness.make(origin: origin)
        let agent = h.connectAgent()
        let rule = Rule(id: "r", action: .allow, destination: Destination(.ip, "192.0.2.1"))
        // The state may be read; every kind of write is refused while nothing is permitted.
        let revisions = try await h.agentDecode(ConfigurationRevisions.self, agent) { $0.configurationRevisions(withReply: $1) }
        #expect(revisions.revision == 1)
        await expectFailure(.unauthorized) { _ = try await self.change(h, agent, [.upsertRule(rule)]) }
        let settingsPayload = try WireCoding.encoder.encode(SettingsChange(expectedRevision: 0, data: Data("{}".utf8)))
        await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.updateSettings(payload: settingsPayload, withReply: $1) } }
        let profilePayload = try WireCoding.encoder.encode(ActiveProfileChange(profileID: nil))
        await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.setActiveProfile(payload: profilePayload, withReply: $1) } }
        // The other origin's setting does not help.
        let other = allowKey == "allowTerminalAccess" ? "allowGUIScripting" : "allowTerminalAccess"
        let permission = #""programAccess":["changeRules"],"programAccessUntil":4000000000"#
        try await apply(h, settings("\"\(other)\":true,\(permission)"))
        await expectFailure(.unauthorized) { _ = try await self.change(h, agent, [.upsertRule(rule)]) }
        try await apply(h, settings("\"\(allowKey)\":true"))
        await expectFailure(.unauthorized) { _ = try await self.change(h, agent, [.upsertRule(rule)]) }
        try await apply(h, settings("\"\(allowKey)\":true,\(permission)"))
        _ = try await change(h, agent, [.upsertRule(rule)])
        await h.shutdown()
    }

    @Test("filter verification flags mismatches between reports and decisions")
    func filterVerificationFlagsMismatchesBetweenReportsAndDecisions() async throws {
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
        #expect(accepted)
        var current = try await status()
        #expect(!current.enabled)
        #expect(current.reportsChecked == 0)
        #expect(current.mismatchCount == 0)
        try await apply(h, settings(#""filterVerification":true"#))
        current = try await status()
        #expect(current.enabled)
        // A matching report is checked and fine.
        accepted = try await h.report(provider, id: allowed.id, disposition: .allow, sequence: 2, sent: 2, received: 2)
        #expect(accepted)
        current = try await status()
        #expect(current.reportsChecked == 1)
        #expect(current.mismatchCount == 0)
        // The provider says it allowed a flow the service denied: refused as before, and now flagged.
        accepted = try await h.report(provider, id: denied.id, disposition: .allow, sequence: 1, sent: 1, received: 0)
        #expect(!accepted)
        // It says it denied a flow the service allowed: accepted (a fallback is legal), flagged once even when repeated.
        accepted = try await h.report(provider, id: allowed.id, disposition: .deny, sequence: 3, sent: 2, received: 2)
        #expect(!accepted, "the first reported disposition of a flow is immutable")
        accepted = try await h.report(provider, id: denied.id, disposition: .deny, sequence: 2, sent: 0, received: 0)
        #expect(accepted)
        // A flow this connection never admitted.
        accepted = try await h.report(provider, id: UUID(), disposition: .allow, sequence: 1, sent: 1, received: 1)
        #expect(!accepted)
        current = try await status()
        let kinds = current.recent.map(\.kind)
        #expect(kinds.contains(.allowedWithoutAllowDecision))
        #expect(kinds.contains(.unknownFlow))
        #expect(kinds.contains(.deniedAllowedFlow), "a deny report for an allowed flow is flagged even though it is refused as a changed disposition")
        #expect(current.mismatchCount == 3)
        #expect(current.recent.first { $0.kind == .allowedWithoutAllowDecision }?.decided == .deny)
        // Switching it on pushed too, with a count of 0, so the kind alone would not do.
        let pushed = await recorder.waitFor {
            $0.received.contains { $0.kinds.contains(.filterVerification) && ($0.state?.filterMismatchCount ?? 0) >= 1 }
        }
        #expect(pushed)
        // Switching it off stops the counting.
        try await apply(h, settings(#""filterVerification":false"#))
        _ = try await h.report(provider, id: UUID(), disposition: .allow, sequence: 1, sent: 1, received: 1)
        let after = try await status()
        #expect(!after.enabled)
        #expect(after.mismatchCount == 3)
        await h.shutdown()
    }

    @Test("additional local ranges feed the local network address set")
    func additionalLocalRangesFeedTheLocalNetworkAddressSet() async throws {
        let rule = Rule(id: "deny-local", action: .deny, destination: Destination(.localNetwork))
        let h = try await ServiceHarness.make(rules: [rule])
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        // 203.0.113.0/24 is not part of the built-in local network: the flow asks.
        let before = try await h.admit(provider, address: "203.0.113.5")
        #expect(before.evaluation.state == .pending)
        // A built-in local address is decided by the rule.
        let builtin = try await h.admit(provider, address: "192.168.7.7")
        #expect(builtin.evaluation.decision?.action == .deny)
        // An invalid range is refused when the settings are saved, and nothing changes.
        let bad = try WireCoding.encoder.encode(
            SettingsChange(expectedRevision: 0, data: Data(settings(monitor: #""additionalLocalRanges":["203.0.113.0/99"]"#).utf8)))
        await expectFailure(.invalid("Invalid additional local network range")) {
            _ = try await h.agentCall(agent) { $0.updateSettings(payload: bad, withReply: $1) }
        }
        let nothing = try await h.agentDecode(SettingsSnapshot.self, agent) { $0.settings(withReply: $1) }
        #expect(nothing.revision == 0)
        // Saving the range re-evaluates the waiting prompt with the new local-network set.
        let good = try WireCoding.encoder.encode(
            SettingsChange(expectedRevision: 0, data: Data(settings(monitor: #""additionalLocalRanges":["203.0.113.0/24"]"#).utf8)))
        _ = try await h.agentCall(agent) { $0.updateSettings(payload: good, withReply: $1) }
        let resolved = try await h.providerCall(provider) { $0.poll(flowID: before.id.uuidString, withReply: $1) }
        let decided = try WireCoding.decoder.decode(ProviderEvaluation.self, from: resolved)
        #expect(decided.state == .decided)
        #expect(decided.decision?.action == .deny)
        #expect(decided.decision?.ruleID == "deny-local")
        // New flows use it, and it survives a later rule edit (the projection adds it every time).
        let after = try await h.admit(provider, address: "203.0.113.200")
        #expect(after.evaluation.decision?.ruleID == "deny-local")
        _ = try await change(h, agent, [.upsertRule(Rule(id: "other", action: .allow, destination: Destination(.ip, "198.51.100.1")))])
        let again = try await h.admit(provider, address: "203.0.113.201")
        #expect(again.evaluation.decision?.ruleID == "deny-local")
        // Removing the range takes it away again.
        let none = try WireCoding.encoder.encode(SettingsChange(expectedRevision: 1, data: Data(settings().utf8)))
        _ = try await h.agentCall(agent) { $0.updateSettings(payload: none, withReply: $1) }
        let removed = try await h.admit(provider, address: "203.0.113.202")
        #expect(removed.evaluation.state == .pending)
        await h.shutdown()
    }

    @Test("saved ranges are in force after a restart")
    func savedRangesAreInForceAfterARestart() async throws {
        let rule = Rule(id: "deny-local", action: .deny, destination: Destination(.localNetwork))
        let first = try await ServiceHarness.make(rules: [rule])
        try await apply(first, settings(monitor: #""additionalLocalRanges":["203.0.113.0/24"]"#))
        await first.shutdown()
        let second = try await ServiceHarness.make(restarting: first)
        defer { Task { await second.shutdown() } }
        let provider = second.connectProvider()
        let flow = try await second.admit(provider, address: "203.0.113.9")
        #expect(
            flow.evaluation.decision?.ruleID == "deny-local",
            "the host built its coordinator without the ranges; the configuration service applied them at startup")
        await second.shutdown()
    }

    @Test("other users connections are hidden unless an administrator may and the setting is off")
    func otherUsersConnectionsAreHiddenUnlessAnAdministratorMayAndTheSettingIsOff() async throws {
        let clock = MutableClock()
        let h = try await ServiceHarness.make(clock: clock.clock)
        defer { Task { await h.shutdown() } }
        func event(_ id: String, user: UInt32, host: String) -> DecisionEvent {
            var flow = Flow(
                id: id, process: ProcessIdentity(path: "/usr/bin/curl"), userID: user, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1",
                remotePort: 443, verifiedHostnames: [host], timestamp: Date(timeIntervalSince1970: 1_800_000_000))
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
            let payload = try WireCoding.encoder.encode(query)
            let rows = try await h.agentDecode([TrafficConnectionRow].self, agent) { $0.trafficConnections(payload: payload, withReply: $1) }
            #expect(rows.allSatisfy { $0.userID != nil })
            return rows.compactMap(\.host).sorted()
        }
        let own = try await hosts(nil)
        let asked = try await hosts(true)
        #expect(own == ["mine.example.com"])
        #expect(asked == ["mine.example.com"], "the default setting hides connections from other users")
        try await apply(h, settings(#""hideConnectionsFromOtherUsers":false"#))
        let everyone = try await hosts(true)
        let stillOwn = try await hosts(false)
        #expect(everyone == ["mine.example.com", "theirs.example.com"])
        #expect(stillOwn == ["mine.example.com"])
        await h.shutdown()
        // A standard user never sees other users' connections, whatever the setting says.
        let standard = try await ServiceHarness.make(writers: [me &+ 9], clock: clock.clock)
        standard.hub.decisionMade(event(UUID().uuidString, user: me, host: "mine.example.com"))
        standard.hub.decisionMade(event(UUID().uuidString, user: me &+ 1, host: "theirs.example.com"))
        await standard.hub.drain()
        try await apply(standard, settings(#""hideConnectionsFromOtherUsers":false"#))
        var query = TrafficConnectionsQuery()
        query.includeOtherUsers = true
        let payload = try WireCoding.encoder.encode(query)
        let connection = standard.connectAgent()
        let rows = try await standard.agentDecode([TrafficConnectionRow].self, connection) { $0.trafficConnections(payload: payload, withReply: $1) }
        #expect(rows.compactMap(\.host) == ["mine.example.com"])
        await standard.shutdown()
    }

    @Test("the setting is applied by the configuration and only writers may change it")
    func theSettingIsAppliedByTheConfigurationAndOnlyWritersMayChangeIt() async throws {
        let h = try await ServiceHarness.make(writers: [])
        defer { Task { await h.shutdown() } }
        let isOnAtStart = await h.hub.isRecording()
        #expect(isOnAtStart, "on by default")
        let off = Data(#"{"schema":1,"settings":{"monitor":{"recordHistory":false}}}"#.utf8)
        let current = await h.configuration.settings()
        await #expect(throws: (any Error).self, "a user who is not a writer changed the setting") {
            _ = try await h.configuration.updateSettings(
                SettingsChange(expectedRevision: current.revision, data: off), as: ConfigurationActor(userID: 501, isAdministrator: false))
        }
        let stillOn = await h.hub.isRecording()
        #expect(stillOn)
        _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: current.revision, data: off))
        let nowOff = await h.hub.isRecording()
        #expect(!nowOff)
    }

    @Test("block all through the configuration service")
    func blockAllThroughTheConfigurationService() async throws {
        let h = try await ServiceHarness.make(rules: [Rule(id: "allow-all", action: .allow)])
        defer { Task { await h.shutdown() } }
        let before = await h.configuration.currentConfiguration()
        let allowed = try await h.coordinator.evaluate(h.manualFlow("one", path: "/tmp/a", instance: "i1"), principal: h.principal)
        #expect(decided(allowed)?.action == .allow)
        let revision = await h.configuration.settings().revision
        let saved = try await h.configuration.updateSettings(
            SettingsChange(expectedRevision: revision, data: Data(#"{"schema":1,"settings":{"general":{"blockAllTraffic":true}}}"#.utf8)))
        let blocked = try await h.coordinator.evaluate(h.manualFlow("two", path: "/tmp/a", instance: "i1"), principal: h.principal)
        #expect(decided(blocked)?.reason == "Blocked: Block All Traffic is on")
        // Through the provider as well: the test process is not exempt.
        let viaProvider = try await h.admit(h.connectProvider(), address: "198.51.100.30")
        #expect(viaProvider.evaluation.decision?.action == .deny)
        #expect(viaProvider.evaluation.decision?.reason == "Blocked: Block All Traffic is on")
        let after = await h.configuration.currentConfiguration()
        #expect(after.revision == before.revision, "no configuration change")
        #expect(after.configuration.policy.rules.map(\.id) == ["allow-all"])
        // The saved setting survives a restart.
        await h.shutdown()
        let second = try await ServiceHarness.make(restarting: h)
        let controls = await second.coordinator.currentControls()
        #expect(controls.blockAllTraffic)
        #expect(controls.allowApplePrograms)
        let afterRestart = try await second.coordinator.evaluate(second.manualFlow("three", path: "/tmp/a", instance: "i1"), principal: second.principal)
        #expect(decided(afterRestart)?.reason == "Blocked: Block All Traffic is on")
        // Switching it off in the saved settings lets rules decide again.
        _ = try await second.configuration.updateSettings(
            SettingsChange(expectedRevision: saved, data: Data(#"{"schema":1,"settings":{"general":{"blockAllTraffic":false}}}"#.utf8)))
        let reopened = try await second.coordinator.evaluate(second.manualFlow("four", path: "/tmp/a", instance: "i1"), principal: second.principal)
        #expect(decided(reopened)?.ruleID == "allow-all")
        await second.shutdown()
    }

    @Test("block all denies waiting prompts when the setting is saved")
    func blockAllDeniesWaitingPromptsWhenTheSettingIsSaved() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        guard case .pending = try await h.coordinator.evaluate(h.manualFlow("wait", path: "/tmp/a", instance: "i1"), principal: h.principal) else {
            Issue.record("Expected a prompt")
            return
        }
        let revision = await h.configuration.settings().revision
        _ = try await h.configuration.updateSettings(
            SettingsChange(expectedRevision: revision, data: Data(#"{"settings":{"general":{"blockAllTraffic":true}}}"#.utf8)))
        let waiting = await h.coordinator.decision(for: "wait")
        #expect(waiting?.action == .deny)
        #expect(waiting?.reason == "Blocked: Block All Traffic is on")
        let pending = await h.coordinator.pendingCount
        #expect(pending == 0)
    }
}
