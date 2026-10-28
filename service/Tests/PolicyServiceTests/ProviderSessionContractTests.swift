import XCTest
import Foundation
import ConnectionHistory
import PolicyCore
@testable import PolicyService

/// The provider role over real code-pinned anonymous XPC: flow ownership per connection, the report refusals, and which clock judges
/// a date-limited rule.
final class ProviderSessionContractTests: XCTestCase, @unchecked Sendable {
    override class func setUp() {
        super.setUp()
        ResponsibleAttribution.setLookupForTesting { _ in nil }
    }

    private func report(
        _ h: ServiceHarness, _ provider: NSXPCConnection, _ id: UUID, _ disposition: Action, at observedAt: Date, sequence: UInt64 = 1, sent: UInt64 = 10,
        received: UInt64 = 10
    ) async throws -> Bool {
        let value = ProviderReport(
            flowID: id, disposition: disposition, observation: TrafficObservation(sequence: sequence, observedAt: observedAt, sent: sent, received: received))
        let payload = try JSONEncoder().encode(value)
        let data = try await h.providerCall(provider) { proxy, reply in proxy.report(payload: payload) { reply(Data([$0 ? 1 : 0]), nil) } }
        return data == Data([1])
    }
    private func admit(_ h: ServiceHarness, _ provider: NSXPCConnection, address: String, at observedAt: Date) async throws -> (UUID, ProviderEvaluation) {
        let id = UUID()
        let envelope = ProviderFlowEnvelope(
            id: id, sourceAppAuditToken: h.token, direction: .outgoing, transport: .tcp, remoteAddress: address, remotePort: 443, observedAt: observedAt)
        let payload = try JSONEncoder().encode(envelope)
        let data = try await h.providerCall(provider) { $0.evaluate(payload: payload, withReply: $1) }
        return (id, try JSONDecoder().decode(ProviderEvaluation.self, from: data))
    }

    /// Pins invariants.md X34 and X09: a flow belongs to the connection that admitted it, and a dropped connection retires all of its flows.
    func testFlowsBelongToTheirConnection() async throws {
        let h = try await ServiceHarness.make(rules: [Rule(id: "allow", action: .allow)])
        defer { Task { await h.shutdown() } }
        let owner = h.connectProvider()
        let other = h.connectProvider()
        let (id, evaluation) = try await h.admit(owner, address: "192.0.2.20")
        XCTAssertEqual(evaluation.state, .decided)
        do {
            _ = try await h.providerCall(other) { $0.poll(flowID: id.uuidString, withReply: $1) }
            XCTFail("another connection polled the flow")
        } catch { XCTAssertEqual(error as? ServiceReplyError, .other("Flow not owned by this connection")) }
        let foreignReport = try await report(h, other, id, .allow, at: Date())
        XCTAssertFalse(foreignReport)
        let foreignRetire = try await h.providerCall(other) { proxy, reply in proxy.retire(flowID: id.uuidString) { reply(Data([$0 ? 1 : 0]), nil) } }
        XCTAssertEqual(foreignRetire, Data([0]))
        let unknown = UUID().uuidString
        do {
            _ = try await h.providerCall(owner) { $0.poll(flowID: unknown, withReply: $1) }
            XCTFail("an unknown flow was polled")
        } catch { XCTAssertEqual(error as? ServiceReplyError, .other("Flow not owned by this connection")) }
        let ownPoll = try await h.providerCall(owner) { $0.poll(flowID: id.uuidString, withReply: $1) }
        XCTAssertEqual(try JSONDecoder().decode(ProviderEvaluation.self, from: ownPoll).decision?.action, .allow)
        // Dropping the owner retires the flow in the coordinator.
        owner.invalidate()
        let retired = await waitUntil { await h.coordinator.decision(for: id.uuidString) == nil }
        XCTAssertTrue(retired)
        await h.shutdown()
    }

    /// Pins invariants.md X35: one test per refusal reason of `report`.
    func testEveryReportRefusalReason() async throws {
        let clock = MutableClock(Date())
        let h = try await ServiceHarness.make(
            rules: [Rule(id: "allow", action: .allow, destination: Destination(.ip, "192.0.2.30"))], clock: clock.clock)
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let start = clock.now
        let (allowed, decided) = try await admit(h, provider, address: "192.0.2.30", at: start)
        XCTAssertEqual(decided.decision?.action, .allow)
        let (asked, waiting) = try await admit(h, provider, address: "192.0.2.31", at: start)
        XCTAssertEqual(waiting.state, .pending)
        var refused: [String: Bool] = [:]
        refused["unknown flow"] = try await report(h, provider, UUID(), .allow, at: start)
        refused["after the service clock"] = try await report(h, provider, allowed, .allow, at: start.addingTimeInterval(60))
        refused["before the flow started"] = try await report(h, provider, allowed, .allow, at: start.addingTimeInterval(-60))
        refused["ask is not a disposition"] = try await report(h, provider, allowed, .ask, at: start)
        refused["allow without an allow decision"] = try await report(h, provider, asked, .allow, at: start)
        for (reason, accepted) in refused { XCTAssertFalse(accepted, reason) }
        // A good report, then the refusals that depend on it.
        let first = try await report(h, provider, allowed, .allow, at: start, sequence: 1, sent: 100, received: 100)
        XCTAssertTrue(first)
        let changedVerdict = try await report(h, provider, allowed, .deny, at: start, sequence: 2, sent: 200, received: 200)
        XCTAssertFalse(changedVerdict, "a repeated report keeps its verdict")
        let backwards = try await report(h, provider, allowed, .allow, at: start, sequence: 3, sent: 50, received: 100)
        XCTAssertFalse(backwards, "cumulative counters never go backwards")
        let forwards = try await report(h, provider, allowed, .allow, at: start, sequence: 4, sent: 300, received: 300)
        XCTAssertTrue(forwards)
        await h.shutdown()
    }

    /// Pins invariants.md K36 (BUG-SVC-03): a date-limited rule is judged against the service's clock, not the time the filter sent.
    func testADateLimitedRuleFollowsTheServiceClock() async throws {
        let clock = MutableClock(Date())
        var rule = Rule(id: "until", action: .allow, destination: Destination(.ip, "192.0.2.40"))
        rule.lifetime = Lifetime(.untilDate, deadline: clock.now.addingTimeInterval(-60))
        let h = try await ServiceHarness.make(rules: [rule], clock: clock.clock)
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        // The filter claims the flow started before the deadline; by the service's clock the rule has expired.
        let (_, evaluation) = try await admit(h, provider, address: "192.0.2.40", at: clock.now.addingTimeInterval(-120))
        XCTAssertNotEqual(evaluation.decision?.ruleID, "until", "an expired rule must not decide the flow")
        // A flow stamped after the deadline is not matched by the rule (the engine's own comparison).
        let (_, later) = try await admit(h, provider, address: "192.0.2.40", at: clock.now)
        XCTAssertNotEqual(later.decision?.ruleID, "until")
        await h.shutdown()
    }
    /// BUG-SVC-03, the other direction: a filter clock that runs ahead does not expire a rule that is live by the service's clock, and
    /// the filter's time still bounds the reports of the flow.
    func testALiveDateLimitedRuleIsNotExpiredByTheFiltersClock() async throws {
        let clock = MutableClock(Date())
        var rule = Rule(id: "until", action: .allow, destination: Destination(.ip, "192.0.2.41"))
        rule.lifetime = Lifetime(.untilDate, deadline: clock.now.addingTimeInterval(60))
        let h = try await ServiceHarness.make(rules: [rule], clock: clock.clock)
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let (_, ahead) = try await admit(h, provider, address: "192.0.2.41", at: clock.now.addingTimeInterval(120))
        XCTAssertEqual(ahead.decision?.ruleID, "until", "a live rule decides the flow whatever time the filter sent")
        // Reports are still bounded by the time the filter observed the flow, not by the service's admission time.
        let (id, behind) = try await admit(h, provider, address: "192.0.2.41", at: clock.now.addingTimeInterval(-30))
        XCTAssertEqual(behind.decision?.ruleID, "until")
        let accepted = try await report(h, provider, id, .allow, at: clock.now.addingTimeInterval(-20))
        XCTAssertTrue(accepted, "a report after the filter's observation time is accepted")
        let early = try await report(h, provider, id, .allow, at: clock.now.addingTimeInterval(-40), sequence: 2, sent: 20, received: 20)
        XCTAssertFalse(early, "a report from before the filter's observation time is refused")
        await h.shutdown()
    }
    /// Pins invariants.md D11 and F29: the three token forms the service fills into lifetime rules from the prompted flow.
    func testLifetimeTokenForms() async throws {
        let boot = BootIdentity.current()
        XCTAssertNotNil(boot.range(of: #"^boot:[0-9]+\.[0-9]+$"#, options: .regularExpression), boot)
        let h = try await ServiceHarness.make(bootID: boot)
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        let admitted = try await h.admit(provider, address: "192.0.2.50")
        let prompts = try await h.prompts(agent)
        let prompt = try XCTUnwrap(prompts.first { $0.flow.id == admitted.id.uuidString })
        let instance = try XCTUnwrap(prompt.flow.process.instanceID)
        XCTAssertTrue(instance.hasPrefix("audit-token:"))
        XCTAssertEqual(Data(base64Encoded: String(instance.dropFirst("audit-token:".count)))?.count, 32)
        let session = try XCTUnwrap(prompt.flow.loginSessionID)
        XCTAssertNotNil(session.range(of: #"^audit-session:[0-9]+$"#, options: .regularExpression), session)
        XCTAssertEqual(prompt.flow.bootID, boot)
        var rule = Rule(id: "until-logout", action: .allow, destination: Destination(.ip, "192.0.2.50"))
        rule.lifetime = Lifetime(.untilLogout)
        let payload = try ConfigurationWire.encoder.encode(PromptReply(token: prompt.token, action: .allow, rule: rule))
        let result = try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: payload, withReply: $1) }
        XCTAssertTrue(result.ruleStored)
        let stored = await h.configuration.currentPolicy().rules.first { $0.id == "until-logout" }
        XCTAssertEqual(stored?.lifetime?.token, session)
        await h.shutdown()
    }
}
