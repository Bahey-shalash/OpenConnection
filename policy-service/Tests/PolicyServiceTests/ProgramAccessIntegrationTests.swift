import Clocks
import Foundation
import PolicyCore
import PolicyWireTestSupport
import PolicyWire
import PortsTestSupport
import Testing

@testable import PolicyService

/// A program other than the app on a real code-pinned connection, next to the app on its own one: what the service itself refuses.
@Suite(.tags(.integration))
struct ProgramAccessIntegrationTests {
    /// The service with a program's listener (`agentServer`) and the app's.
    private struct Rig {
        let service: ServiceHarness
        let app: AuthenticatedAgentListener
        func connectApp() -> NSXPCConnection { service.connect(app.listener.endpoint, AgentRPC.self) }
        func save(_ json: String, from connection: NSXPCConnection) async throws {
            let revision = await service.configuration.settings().revision
            let payload = try WireCoding.encoder.encode(SettingsChange(expectedRevision: revision, data: Data(json.utf8)))
            _ = try await service.agentCall(connection) { $0.updateSettings(payload: payload, withReply: $1) }
        }
        func log(_ connection: NSXPCConnection) async throws -> [ProgramAccessEntry] {
            try await service.agentDecode([ProgramAccessEntry].self, connection) { $0.programAccessLog?(withReply: $1) }
        }
        func stop() async {
            await app.stop()
            await service.shutdown()
        }
    }
    private func rig(clock: (any WallClock)? = nil) async throws -> Rig {
        let service = try await ServiceHarness.make(origin: .terminal, clock: clock)
        let app = AuthenticatedAgentListener(
            listener: .anonymous(), pin: service.pin, coordinator: service.coordinator, configuration: service.configuration, traffic: service.hub,
            writers: .listed([geteuid()]), originClassifier: FixedClientOrigin(.direct), accessLog: service.accessLog)
        app.activate()
        return Rig(service: service, app: app)
    }
    private func permitting(_ access: [ProgramAccess], until: Int64 = 4_000_000_000) -> String {
        let names = access.map { "\"" + $0.rawValue + "\"" }.joined(separator: ",")
        return #"{"settings":{"security":{"allowTerminalAccess":true,"programAccess":[\#(names)],"programAccessUntil":\#(until)}}}"#
    }

    /// Pins invariants.md X25 and F32: with every permission there is, a program still cannot see, answer or cancel a prompt.
    @Test("no program can answer a prompt, whatever it was permitted")
    func noProgramCanAnswerAPrompt() async throws {
        let rig = try await rig()
        let h = rig.service
        let program = h.connectAgent()
        let app = rig.connectApp()
        try await rig.save(permitting(ProgramAccess.allCases), from: app)
        _ = try await h.admit(h.connectProvider(), address: "192.0.2.50")
        let prompt = try #require(try await h.prompts(app).first)
        let bare = try WireCoding.encoder.encode(PromptReply(token: prompt.token, action: .allow))
        let cancel = try WireCoding.encoder.encode(PromptCancelRequest(token: prompt.token))
        let calls: [(String, (any AgentRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void)] = [
            ("prompts", { $0.prompts(withReply: $1) }),
            ("respond", { $0.respond(token: prompt.token.uuidString, action: "allow", withReply: $1) }),
            ("respondWithRule", { $0.respondWithRule(payload: bare, withReply: $1) }),
            ("cancelPrompt", { $0.cancelPrompt(payload: cancel, withReply: $1) }),
            ("cancelTerminatedPrompts", { $0.cancelTerminatedPrompts(withReply: $1) }),
            ("programAccessLog", { $0.programAccessLog?(withReply: $1) })
        ]
        for (name, call) in calls {
            await #expect(throws: ServiceReplyError.unauthorized, "\(name)") { _ = try await h.agentCall(program, call) }
        }
        #expect(try await h.prompts(app).map(\.token) == [prompt.token], "it still waits for the person")
        let refused = try await rig.log(app).filter { $0.outcome == .refused }.map(\.operation)
        #expect(Set(refused) == Set(calls.map(\.0)))
        let answered = try await h.agentDecode(PromptReplyResult.self, app) { $0.respondWithRule(payload: bare, withReply: $1) }
        #expect(answered.decision.action == .allow)
        await rig.stop()
    }

    @Test("a permission ends by itself and no program can renew or widen it")
    func aPermissionEnds() async throws {
        let clock = ManualClock()
        let end = Int64(clock.now().timeIntervalSince1970) + 3_600
        let rig = try await rig(clock: clock)
        let h = rig.service
        let program = h.connectAgent()
        let app = rig.connectApp()
        await #expect(throws: ServiceReplyError.unauthorized) { _ = try await h.agentCall(program) { $0.history(withReply: $1) } }
        try await rig.save(permitting([.readHistory, .changeSettings], until: end), from: app)
        _ = try await h.agentCall(program) { $0.history(withReply: $1) }
        for wider in [permitting([.readHistory, .changeSettings], until: end + 1), permitting([.changeRules, .changeSettings], until: end)] {
            await #expect(throws: ServiceReplyError.unauthorized) { try await rig.save(wider, from: program) }
        }
        clock.advance(by: 3_600)
        await #expect(throws: ServiceReplyError.unauthorized) { _ = try await h.agentCall(program) { $0.history(withReply: $1) } }
        await #expect(throws: ServiceReplyError.unauthorized) { try await rig.save("{}", from: program) }
        let log = try await rig.log(app)
        let permitted = try #require(log.compactMap(\.permitted).first)
        #expect(permitted.access == ["changeSettings", "readHistory"])
        #expect(permitted.until == end)
        #expect(log.contains { $0.operation == "history" && $0.outcome == .done && $0.origin == .terminal })
        #expect(log.contains { $0.operation == "updateSettings" && $0.outcome == .refused })
        await rig.stop()
    }

    @Test("a permission lasts no longer when the clock is set back meanwhile, and a program cannot restart it")
    func aClockSetBackDoesNotStretchAPermission() async throws {
        let clock = ManualClock()
        let end = Int64(clock.now().timeIntervalSince1970) + 3_600
        let rig = try await rig(clock: clock)
        let h = rig.service
        let program = h.connectAgent()
        let app = rig.connectApp()
        try await rig.save(permitting([.readHistory, .changeSettings], until: end), from: app)
        clock.setWallClock(to: clock.now().addingTimeInterval(-86_400))
        clock.advance(by: 3_000)
        _ = try await h.agentCall(program) { $0.history(withReply: $1) }
        try await rig.save(permitting([.readHistory, .changeSettings], until: end - 1), from: program)
        clock.advance(by: 600)
        await #expect(throws: ServiceReplyError.unauthorized) { _ = try await h.agentCall(program) { $0.history(withReply: $1) } }
        await #expect(throws: ServiceReplyError.unauthorized) { try await rig.save("{}", from: program) }
        let another = Int64(clock.now().timeIntervalSince1970) + 3_600
        try await rig.save(permitting([.readHistory], until: another), from: app)
        clock.advance(by: 3_000)
        _ = try await h.agentCall(program) { $0.history(withReply: $1) }
        await rig.stop()
    }

    @Test("the time a Mac sleeps counts for a permission when the clock was set back")
    func aPermissionEndsDuringSleep() async throws {
        let clock = ManualClock()
        let end = Int64(clock.now().timeIntervalSince1970) + 3_600
        let rig = try await rig(clock: clock)
        let program = rig.service.connectAgent()
        try await rig.save(permitting([.readHistory], until: end), from: rig.connectApp())
        clock.setWallClock(to: clock.now().addingTimeInterval(-86_400))
        clock.sleepMac(for: 1_800)
        _ = try await rig.service.agentCall(program) { $0.history(withReply: $1) }
        clock.sleepMac(for: 8 * 3_600)
        await #expect(throws: ServiceReplyError.unauthorized) { _ = try await rig.service.agentCall(program) { $0.history(withReply: $1) } }
        await rig.stop()
    }

    /// Pins invariants.md F36: a program with no permission may suggest a rule and nothing more; the owner switches it on, and the log names it.
    @Test("a suggested rule waits for the owner")
    func aSuggestedRuleWaitsForTheOwner() async throws {
        let rig = try await rig()
        let h = rig.service
        let program = h.connectAgent()
        let app = rig.connectApp()
        let payload = try WireCoding.encoder.encode(RuleProposal(action: .allow, address: "192.0.2.50"))
        let result = try await h.agentDecode(RuleProposalResult.self, program) { $0.proposeRule?(payload: payload, withReply: $1) }
        let rule = try #require(await h.configuration.currentPolicy().rules.first { $0.id == result.ruleID })
        #expect(rule.isWaitingProposal)
        #expect(rule.userID == geteuid())
        let change = try WireCoding.encoder.encode(
            ConfigurationChange(expectedRevision: result.revision, operations: [.setRuleEnabled(id: rule.id, enabled: true)]))
        await #expect(throws: ServiceReplyError.unauthorized) {
            _ = try await h.agentCall(program) { $0.updateConfiguration(payload: change, withReply: $1) }
        }
        _ = try await h.admit(h.connectProvider(), address: "192.0.2.50")
        #expect(try await h.prompts(app).count == 1, "the connection is still asked about")
        _ = try await h.agentCall(app) { $0.updateConfiguration(payload: change, withReply: $1) }
        #expect(await h.configuration.currentPolicy().rules.first { $0.id == rule.id }?.enabled != false)
        let log = try await rig.log(app)
        #expect(log.contains { $0.operation == "proposeRule" && $0.outcome == .done && $0.origin == .terminal })
        await rig.stop()
    }
}
