import Clocks
import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import ProcessIdentityTestSupport
import SharedTestSupport
import Testing
import TrafficStats

@testable import PolicyService

/// The parts of the service a provider connection and two agents meet, built on one manual clock and scripted processes.
private struct ParityRig {
    let directory: URL
    let clock: ManualClock
    let coordinator: PolicyCoordinator
    let hub: TrafficStatsHub
    let session: ProviderFlowSession
    let tokens: [UInt32: Data]
    let sessionID: String
    private static let topic = "HistoryParity"
    private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    static func make(scratch: ScratchFolder) async throws -> ParityRig {
        let directory = try scratch.privateDirectory()
        let clock = ManualClock(now: t0)
        let signing = FakeCodeSigning()
        var tokens: [UInt32: Data] = [:]
        for (user, path) in [(UInt32(501), "/Applications/Alpha.app/Contents/MacOS/Alpha"), (UInt32(502), "/usr/local/bin/beta")] {
            let token = try userToken(user: user, pid: Int32(user) + 9_000)
            var code = FakeCode.adHoc(identifier: (path as NSString).lastPathComponent)
            code.cdHash = Data(SHA256.hash(data: Data(path.utf8)).prefix(20))
            code.executablePath = path
            signing.register(code, auditToken: token)
            tokens[user] = token
        }
        var hide = Rule(id: "hide-chat", action: .allow, destination: Destination(.ip, "192.0.2.77"))
        hide.hideFromMonitor = true
        let rules = [
            Rule(id: "allow-web", action: .allow, destination: Destination(.ip, "192.0.2.10")),
            Rule(id: "allow-api", action: .allow, destination: Destination(.ip, "192.0.2.11")),
            Rule(id: "deny-ads", action: .deny, destination: Destination(.ip, "192.0.2.66")), hide
        ]
        let liveness = ScriptedLiveness()
        let hub = try TrafficStatsHub(
            directory: directory.appendingPathComponent("traffic"), key: SymmetricKey(data: Data(repeating: 6, count: 32)), durable: false, clock: clock)
        let coordinator = try PolicyCoordinator(
            policy: Policy(rules: rules), clock: clock, observer: hub, liveness: liveness,
            appleVerifier: AuditTokenAppleVerifier(checker: CodeSignatureChecker(inspector: signing, clock: clock), clock: clock),
            ancestry: KernelProcessAncestry(liveness: liveness))
        let resolver = TrustedFlowResolver(identity: ProcessIdentityResolver(inspector: signing, clock: clock), responsible: .disabled)
        let session = ProviderFlowSession(admission: coordinator, flowResolver: resolver, traffic: hub)
        let asid = try AuditProcessIdentity.inspectToken(#require(tokens[501])).auditSessionID
        return ParityRig(
            directory: directory, clock: clock, coordinator: coordinator, hub: hub, session: session, tokens: tokens,
            sessionID: "audit-session:\(asid)")
    }

    /// A fixed audit token for a scripted process of `user` (audit, effective and real user, group 20, audit session 100000), so the
    /// scripted code signing answers for it and the goldens do not depend on the process running the tests.
    private static func userToken(user: UInt32, pid: Int32) throws -> Data {
        let words: [UInt32] = [user, user, 20, user, 20, UInt32(bitPattern: pid), 100_000, 1]
        return words.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static func flowID(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))! }

    func advance(_ seconds: TimeInterval) { clock.advance(by: seconds) }
    /// Sets the clock to `offset` seconds after the scenario's start; earlier than now steps it back.
    func setTime(_ offset: TimeInterval) { clock.setWallClock(to: Self.t0.addingTimeInterval(offset)) }

    /// Admits flow `n` as the filter does, observed now. Returns the state and the decided action.
    func admit(_ n: Int, user: UInt32, address: String) async throws -> String {
        let envelope = ProviderFlowEnvelope(
            id: Self.flowID(n), sourceAppAuditToken: try #require(tokens[user]), direction: .outgoing, transport: .tcp, remoteAddress: address,
            remotePort: 443, observedAt: clock.now())
        let evaluation = try await session.evaluate(envelope)
        await hub.drain()
        return "\(evaluation.state.rawValue) \(evaluation.decision?.action.rawValue ?? "-") \(evaluation.decision?.ruleID ?? "-")"
    }
    /// Answers the waiting prompt of flow `n` and polls it as the filter would.
    func answerPrompt(_ n: Int, user: UInt32, _ action: Action) async throws -> String {
        let principal = AgentPrincipal(userID: user, sessionID: sessionID)
        let prompts = await coordinator.outstandingPrompts(for: principal)
        let prompt = try #require(prompts.first { $0.flow.id == Self.flowID(n).uuidString })
        _ = try await coordinator.respond(token: prompt.token, action: action, principal: principal)
        let polled = try await session.poll(Self.flowID(n).uuidString)
        await hub.drain()
        return "\(polled.state.rawValue) \(polled.decision?.action.rawValue ?? "-")"
    }
    /// A report observed now. Returns "accepted" or the refusal.
    func report(_ n: Int, _ disposition: Action, sequence: UInt64, sent: UInt64, received: UInt64, closed: Bool = false) async -> String {
        let observation = TrafficObservation(sequence: sequence, observedAt: clock.now(), sent: sent, received: received, closed: closed)
        do {
            try await session.report(ProviderReport(flowID: Self.flowID(n), disposition: disposition, observation: observation))
            await hub.drain()
            return "accepted"
        } catch {
            await hub.drain()
            return "refused \(error)"
        }
    }
    private func calls(_ user: UInt32) -> AgentTrafficCalls {
        AgentTrafficCalls(
            authority: AgentAuthority(
                principal: AgentPrincipal(userID: user, sessionID: sessionID), actor: ConfigurationActor(userID: user, isAdministrator: false),
                configuration: nil, accessLog: nil), traffic: hub, coordinator: coordinator, dns: nil)
    }
    func hideConnections(_ flows: [Int], user: UInt32) async throws -> Any {
        let payload = try WireCoding.encoder.encode(HideRequest(flowIDs: flows.map { Self.flowID($0).uuidString }))
        return try JSONSerialization.jsonObject(with: try await calls(user).hideConnections(payload))
    }
    func legacyHide(_ n: Int, user: UInt32) async -> Bool { await calls(user).hide(flowID: Self.flowID(n).uuidString) }

    /// Every agent reply of each user now, compared with the recorded `checkpoint-<name>-user-<uid>.json` after the named `deltas`.
    /// The recordings are the retired store's answers and are never written again.
    func checkpoint(_ name: String, log: [String: Any], deltas: [ParityDelta] = [], sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for user in tokens.keys.sorted() {
            var replies = try await replies(of: user)
            replies["scenario"] = log
            let produced: Any = try JSONSerialization.jsonObject(with: try JSONSerialization.data(withJSONObject: replies))
            let recorded = try Data(contentsOf: GoldenFile.url(Self.topic, "checkpoint-\(name)-user-\(user).json"))
            var expected = try JSONSerialization.jsonObject(with: recorded)
            for delta in deltas + [HistoryParityDeltas.rowsSayHowTheyWent] {
                delta.apply(to: &expected, produced: produced, user: user, sourceLocation: sourceLocation)
            }
            func text(_ value: Any) throws -> String {
                String(
                    decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]), as: UTF8.self)
            }
            #expect(try text(produced) == text(expected), "checkpoint \(name), user \(user): only the named deltas differ", sourceLocation: sourceLocation)
        }
    }

    private func replies(of user: UInt32) async throws -> [String: Any] {
        let calls = calls(user)
        let now = Int64(clock.now().timeIntervalSince1970)
        func json(_ data: Data) throws -> Any { try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) }
        func encode<T: Encodable>(_ value: T) throws -> Data { try WireCoding.encoder.encode(value) }
        var out: [String: Any] = [:]
        out["history"] = try json(try await calls.historySnapshot())
        for dimension in [TrafficDimension.process, .host, .domain, .rule] {
            for window in [Int64?.none, 3_600, 86_400, 259_200] {
                let query = TrafficTopQuery(dimension: dimension, windowSeconds: window, limit: 100)
                out["top.\(dimension.rawValue).\(window.map(String.init) ?? "all")"] = try json(try await calls.top(try encode(query)))
            }
            var byConnections = TrafficTopQuery(dimension: dimension, windowSeconds: nil, limit: 100)
            byConnections.metric = .connections
            out["top.\(dimension.rawValue).all.connections"] = try json(try await calls.top(try encode(byConnections)))
        }
        for (label, span, step) in [("5m", Int64(300), Int64(1)), ("1h", 3_600, 10), ("1d", 86_400, 60), ("3d", 259_200, 600)] {
            for dimension in [TrafficDimension.all, .hidden] {
                let query = TrafficSeriesQuery(dimension: dimension, from: now - span + 1, to: now, step: step)
                let points = try JSONSerialization.jsonObject(with: try await calls.series(try encode(query))) as? [[String: Any]] ?? []
                // Only the buckets that hold something: the zero-filled gaps are implied by the step.
                out["series.\(dimension.rawValue).\(label)"] = points.filter { point in
                    let totals = point["totals"] as? [String: Any] ?? [:]
                    return totals.values.contains { ($0 as? Int ?? 0) != 0 }
                }
            }
        }
        let alpha = TrafficSeriesQuery(dimension: .process, name: "/Applications/Alpha.app/Contents/MacOS/Alpha", from: now - 86_399, to: now, step: 3_600)
        out["series.process.alpha.1d"] = try json(try await calls.series(try encode(alpha)))
        out["connections"] = try json(try await calls.connections(try encode(TrafficConnectionsQuery())))
        var active = TrafficConnectionsQuery()
        active.activeOnly = true
        out["connections.active"] = try json(try await calls.connections(try encode(active)))
        var overview = try json(try await calls.overview()) as? [String: Any]
        overview?["seenPrograms"] = nil  // The retired store had none, and it is another one after each start.
        out["overview"] = overview
        out["ruleUsage"] = try json(try await calls.ruleUsage())
        out["status"] = try json(try await calls.status())
        var geo = TrafficGeoSummaryQuery()
        geo.windowSeconds = nil
        out["geo"] = try json(try await calls.geoSummary(try encode(geo)))
        return out
    }
}

/// The one store gives the answers both history stores gave, apart from the named differences (history-store-design.md, plan
/// steps 1 and 6).
///
/// One scripted two-day scenario drives the provider session, the coordinator and `TrafficStatsHub` on a manual clock: two users, a
/// prompt, a deny, a "hide from monitor" rule, a hide RPC, the retired history store's capacity edge (it held four flows), an idle
/// open flow and a clock stepped back. Each checkpoint compares every agent reply of each user (the legacy `history` and every
/// traffic call) with what the two stores answered, recorded in `Golden/HistoryParity/` before the history store went. Every
/// difference is a `ParityDelta` named after section 6 of the design.
///
/// Deterministic under parallel runs: its clock, tokens, scripted code signing and folder belong to the one test.
struct HistoryParityTests {
    private let scratch = ScratchFolder("service")
    @Test("a two-day scenario answers as recorded, apart from the named deltas")
    func twoDayScenarioAnswersAsRecorded() async throws {
        let rig = try await ParityRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        var log: [String: Any] = [:]

        // Day 1. An allowed flow of user 501 with three reports, the last one closing it.
        let web = try await rig.admit(1, user: 501, address: "192.0.2.10")
        log["web.admitted"] = web
        log["web.report1"] = await rig.report(1, .allow, sequence: 1, sent: 100, received: 1000)
        rig.advance(5)
        log["web.report2"] = await rig.report(1, .allow, sequence: 2, sent: 300, received: 5000)
        // A denied flow of user 502, reported closed at once.
        rig.advance(5)
        log["ads.admitted"] = try await rig.admit(2, user: 502, address: "192.0.2.66")
        log["ads.report1"] = await rig.report(2, .deny, sequence: 1, sent: 0, received: 0, closed: true)
        // A prompt: user 501 answers it five seconds later, so the decision time differs from the filter's observation.
        rig.advance(10)
        log["prompt.admitted"] = try await rig.admit(3, user: 501, address: "192.0.2.88")
        rig.advance(5)
        log["prompt.answered"] = try await rig.answerPrompt(3, user: 501, .allow)
        log["prompt.report1"] = await rig.report(3, .allow, sequence: 1, sent: 50, received: 500)
        // A "hide from monitor" rule: the flow is hidden at the next settle.
        rig.advance(5)
        log["chat.admitted"] = try await rig.admit(4, user: 501, address: "192.0.2.77")
        log["chat.report1"] = await rig.report(4, .allow, sequence: 1, sent: 10, received: 20)
        // An open flow of user 502 that is reported once and then goes quiet for good.
        rig.advance(10)
        log["idle.admitted"] = try await rig.admit(5, user: 502, address: "192.0.2.11")
        log["idle.report1"] = await rig.report(5, .allow, sequence: 1, sent: 5, received: 5)
        rig.advance(20)
        log["web.report3"] = await rig.report(1, .allow, sequence: 3, sent: 400, received: 6000, closed: true)
        // The hide RPC: user 501 hides the closed web flow.
        rig.advance(40)
        log["hide.web"] = try await rig.hideConnections([1], user: 501)
        rig.advance(20)
        try await rig.checkpoint("A", log: log, deltas: [HistoryParityDeltas.hiddenInOneRewrite(recorded: 14)])

        // The wall clock is stepped back 90 s: a flow admitted and reported at the earlier time.
        rig.setTime(30)
        log["back.admitted"] = try await rig.admit(6, user: 501, address: "192.0.2.10")
        rig.advance(5)
        log["back.report1"] = await rig.report(6, .allow, sequence: 1, sent: 70, received: 700, closed: true)
        try await rig.checkpoint("B", log: log, deltas: [HistoryParityDeltas.hiddenInOneRewrite(recorded: 16)])

        // Day 2. The retired history store held four visible flows: more flows than that met its capacity edge.
        rig.setTime(90_000)
        for flow in 7...11 {
            log["day2.\(flow).admitted"] = try await rig.admit(flow, user: 502, address: "192.0.2.10")
            log["day2.\(flow).report1"] = await rig.report(flow, .allow, sequence: 1, sent: UInt64(flow), received: UInt64(10 * flow))
            rig.advance(60)
        }
        log["prompt.report2"] = await rig.report(3, .allow, sequence: 2, sent: 80, received: 900, closed: true)
        rig.advance(3_600)
        log["hide.legacy.prompt"] = await rig.legacyHide(3, user: 501)
        rig.setTime(2 * 86_400 - 60)
        try await rig.checkpoint("C", log: log, deltas: HistoryParityDeltas.dayTwo)
    }
}
