import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// Flow ownership per connection, the report refusals, and which clock judges a date-limited rule.
extension ProviderEndpointIntegrationTests {
    func report(
        _ h: ServiceHarness, _ provider: NSXPCConnection, _ id: UUID, _ disposition: Action, at observedAt: Date, sequence: UInt64 = 1, sent: UInt64 = 10,
        received: UInt64 = 10
    ) async throws -> Bool {
        let value = ProviderReport(
            flowID: id, disposition: disposition, observation: TrafficObservation(sequence: sequence, observedAt: observedAt, sent: sent, received: received))
        let payload = try WireCoding.encoder.encode(value)
        let data = try await h.providerCall(provider) { proxy, reply in proxy.report(payload: payload) { reply(Data([$0 ? 1 : 0]), nil) } }
        return data == Data([1])
    }

    func admit(_ h: ServiceHarness, _ provider: NSXPCConnection, address: String, at observedAt: Date) async throws -> (UUID, ProviderEvaluation) {
        let id = UUID()
        let envelope = ProviderFlowEnvelope(
            id: id, sourceAppAuditToken: h.token, direction: .outgoing, transport: .tcp, remoteAddress: address, remotePort: 443, observedAt: observedAt)
        let payload = try WireCoding.encoder.encode(envelope)
        let data = try await h.providerCall(provider) { $0.evaluate(payload: payload, withReply: $1) }
        return (id, try WireCoding.decoder.decode(ProviderEvaluation.self, from: data))
    }

    /// Pins invariants.md X34 and X09: a flow belongs to the connection that admitted it, and a dropped connection retires all of its flows.
    @Test("flows belong to their connection")
    func flowsBelongToTheirConnection() async throws {
        let h = try await ServiceHarness.make(rules: [Rule(id: "allow", action: .allow)])
        defer { Task { await h.shutdown() } }
        let owner = h.connectProvider()
        let other = h.connectProvider()
        let (id, evaluation) = try await h.admit(owner, address: "192.0.2.20")
        #expect(evaluation.state == .decided)
        await #expect(throws: ServiceReplyError.other("Flow not owned by this connection"), "another connection polled the flow") {
            _ = try await h.providerCall(other) { $0.poll(flowID: id.uuidString, withReply: $1) }
        }
        let foreignReport = try await report(h, other, id, .allow, at: Date())
        #expect(!foreignReport)
        let foreignRetire = try await h.providerCall(other) { proxy, reply in proxy.retire(flowID: id.uuidString) { reply(Data([$0 ? 1 : 0]), nil) } }
        #expect(foreignRetire == Data([0]))
        let unknown = UUID().uuidString
        await #expect(throws: ServiceReplyError.other("Flow not owned by this connection"), "an unknown flow was polled") {
            _ = try await h.providerCall(owner) { $0.poll(flowID: unknown, withReply: $1) }
        }
        let ownPoll = try await h.providerCall(owner) { $0.poll(flowID: id.uuidString, withReply: $1) }
        #expect(try WireCoding.decoder.decode(ProviderEvaluation.self, from: ownPoll).decision?.action == .allow)
        // Dropping the owner retires the flow in the coordinator.
        owner.invalidate()
        let retired = await waitForTeardown { await h.coordinator.decision(for: id.uuidString) == nil }
        #expect(retired)
        await h.shutdown()
    }

    /// A call for flows to end stays open until there are any, belongs to its connection, and does not keep a stopping service waiting.
    @Test("the open call for flows to end is answered by its own connection's flows and by a shutdown")
    func flowsToEndReachTheirConnection() async throws {
        let h = try await ServiceHarness.make(rules: [Rule(id: "allow", action: .allow)])
        defer { Task { await h.shutdown() } }
        let owner = h.connectProvider()
        let other = h.connectProvider()
        let (id, _) = try await h.admit(owner, address: "192.0.2.20")
        let idle = Task { try await h.providerCall(other) { $0.flowsToEnd(withReply: $1) } }
        await h.coordinator.setControls(TrafficControls(blockAllTraffic: true))
        let ending = try await h.providerCall(owner) { $0.flowsToEnd(withReply: $1) }
        #expect(try WireCoding.decoder.decode(FlowsToEndReply.self, from: ending).flowIDs == [id])
        await h.shutdown()
        await #expect(throws: (any Error).self, "the other connection had nothing to end") { _ = try await idle.value }
    }

    /// Pins R-30: the filter asked four times a second whether a question was answered, and learned the answer up to that much later.
    @Test("the call for a waiting flow's decision is ended by the answer, by the flow's end and by a shutdown", .timeLimit(.minutes(1)))
    func pollWaitsForTheDecision() async throws {
        let h = try await ServiceHarness.make(rules: [])
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let connection = XPCConnectionReference(connection: provider)
        func poll(_ id: UUID) -> Task<Data, any Error> {
            Task { try await h.providerCall(connection.connection) { $0.poll(flowID: id.uuidString, withReply: $1) } }
        }
        let agent = h.connectAgent()
        let (answered, evaluation) = try await h.admit(provider, address: "192.0.2.31")
        #expect(evaluation.state == .pending)
        let open = poll(answered)
        let prompt = try #require(try await h.prompts(agent).first)
        _ = try await h.agentCall(agent) { $0.respond(token: prompt.token.uuidString, action: "allow", withReply: $1) }
        #expect(try WireCoding.decoder.decode(ProviderEvaluation.self, from: try await open.value).decision?.action == .allow)

        let (retired, _) = try await h.admit(provider, address: "192.0.2.32")
        let gone = poll(retired)
        _ = try await h.providerCall(provider) { proxy, reply in proxy.retire(flowID: retired.uuidString) { reply(Data([$0 ? 1 : 0]), nil) } }
        // Refused when the end of the flow came first, else ended by it.
        if let data = try? await gone.value { #expect(try WireCoding.decoder.decode(ProviderEvaluation.self, from: data).state == .pending) }

        let (last, _) = try await h.admit(provider, address: "192.0.2.33")
        let left = poll(last)
        await h.shutdown()
        // A stopping service denies its questions, unless the connection went first.
        if let data = try? await left.value { #expect(try WireCoding.decoder.decode(ProviderEvaluation.self, from: data).decision?.action != .allow) }
    }

    /// Pins invariants.md X35: one test per refusal reason of `report`.
    @Test("every report refusal reason")
    func everyReportRefusalReason() async throws {
        let clock = MutableClock(Date())
        let h = try await ServiceHarness.make(
            rules: [Rule(id: "allow", action: .allow, destination: Destination(.ip, "192.0.2.30"))], clock: clock.clock)
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let start = clock.now
        let (allowed, decided) = try await admit(h, provider, address: "192.0.2.30", at: start)
        #expect(decided.decision?.action == .allow)
        let (asked, waiting) = try await admit(h, provider, address: "192.0.2.31", at: start)
        #expect(waiting.state == .pending)
        var refused: [String: Bool] = [:]
        refused["unknown flow"] = try await report(h, provider, UUID(), .allow, at: start)
        refused["ask is not a disposition"] = try await report(h, provider, allowed, .ask, at: start)
        refused["allow without an allow decision"] = try await report(h, provider, asked, .allow, at: start)
        for (reason, accepted) in refused { #expect(!accepted, "\(reason)") }
        // A good report, then the refusals that depend on it.
        // Its time is before the flow's start, as after the clock was set back.
        let first = try await report(h, provider, allowed, .allow, at: start.addingTimeInterval(-60), sequence: 1, sent: 100, received: 100)
        #expect(first)
        let changedVerdict = try await report(h, provider, allowed, .deny, at: start, sequence: 2, sent: 200, received: 200)
        #expect(!changedVerdict, "a repeated report keeps its verdict")
        let backwards = try await report(h, provider, allowed, .allow, at: start, sequence: 3, sent: 50, received: 100)
        #expect(!backwards, "cumulative counters never go backwards")
        let forwards = try await report(h, provider, allowed, .allow, at: start, sequence: 4, sent: 300, received: 300)
        #expect(forwards)
        await h.shutdown()
    }

    /// Pins invariants.md K36 (BUG-SVC-03): a date-limited rule is judged against the service's clock, not the time the filter sent.
    @Test("a date limited rule follows the service clock")
    func aDateLimitedRuleFollowsTheServiceClock() async throws {
        let clock = MutableClock(Date())
        var rule = Rule(id: "until", action: .allow, destination: Destination(.ip, "192.0.2.40"))
        rule.lifetime = Lifetime(.untilDate, deadline: clock.now.addingTimeInterval(-60))
        let h = try await ServiceHarness.make(rules: [rule], clock: clock.clock)
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        // The filter claims the flow started before the deadline; by the service's clock the rule has expired.
        let (_, evaluation) = try await admit(h, provider, address: "192.0.2.40", at: clock.now.addingTimeInterval(-120))
        #expect(evaluation.decision?.ruleID != "until", "an expired rule must not decide the flow")
        // A flow stamped after the deadline is not matched by the rule (the engine's own comparison).
        let (_, later) = try await admit(h, provider, address: "192.0.2.40", at: clock.now)
        #expect(later.decision?.ruleID != "until")
        await h.shutdown()
    }

    /// BUG-SVC-03, the other direction: a filter clock that runs ahead does not expire a rule that is live by the service's clock, and
    /// neither does one that runs behind.
    @Test("a live date limited rule is not expired by the filters clock")
    func aLiveDateLimitedRuleIsNotExpiredByTheFiltersClock() async throws {
        let clock = MutableClock(Date())
        var rule = Rule(id: "until", action: .allow, destination: Destination(.ip, "192.0.2.41"))
        rule.lifetime = Lifetime(.untilDate, deadline: clock.now.addingTimeInterval(60))
        let h = try await ServiceHarness.make(rules: [rule], clock: clock.clock)
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let (_, ahead) = try await admit(h, provider, address: "192.0.2.41", at: clock.now.addingTimeInterval(120))
        #expect(ahead.decision?.ruleID == "until", "a live rule decides the flow whatever time the filter sent")
        let (_, behind) = try await admit(h, provider, address: "192.0.2.41", at: clock.now.addingTimeInterval(-30))
        #expect(behind.decision?.ruleID == "until")
        await h.shutdown()
    }

    /// Pins invariants.md D11 and F29: the three token forms the service fills into lifetime rules from the prompted flow.
    @Test("lifetime tokens take the boot, process and session forms")
    func lifetimeTokenForms() async throws {
        let boot = BootIdentity.current()
        #expect(boot.range(of: #"^boot:[0-9A-F-]{36}$"#, options: .regularExpression) != nil, "\(boot)")
        let h = try await ServiceHarness.make(bootID: boot)
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        let admitted = try await h.admit(provider, address: "192.0.2.50")
        let prompts = try await h.prompts(agent)
        let prompt = try #require(prompts.first { $0.flow.id == admitted.id.uuidString })
        let instance = try #require(prompt.flow.process.instanceID)
        #expect(instance.hasPrefix("audit-token:"))
        #expect(Data(base64Encoded: String(instance.dropFirst("audit-token:".count)))?.count == 32)
        let session = try #require(prompt.flow.loginSessionID)
        #expect(session.range(of: #"^audit-session:[0-9]+$"#, options: .regularExpression) != nil, "\(session)")
        #expect(prompt.flow.bootID == boot)
        var rule = Rule(id: "until-logout", action: .allow, destination: Destination(.ip, "192.0.2.50"))
        rule.lifetime = Lifetime(.untilLogout)
        let payload = try WireCoding.encoder.encode(PromptReply(token: prompt.token, action: .allow, rule: rule))
        let result = try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: payload, withReply: $1) }
        #expect(result.ruleStored)
        let stored = await h.configuration.currentPolicy().rules.first { $0.id == "until-logout" }
        #expect(stored?.lifetime?.token == session)
        await h.shutdown()
    }
}
