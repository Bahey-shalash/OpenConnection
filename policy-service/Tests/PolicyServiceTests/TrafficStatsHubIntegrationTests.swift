import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing
import TrafficStats

@testable import PolicyService

/// The `settings.monitor.recordHistory` switch (history-store-design.md, section 3): off, nothing that names a program or a server is
/// written to disk, and the monitor works from memory. The provider rig reports its own process.
@Suite(.tags(.integration))
struct TrafficStatsHubIntegrationTests {
    private let scratch = ScratchFolder("service")
    @Test("off keeps no name on disk but the totals the rule usage and the live view")
    func offKeepsNoNameOnDiskButTheTotalsTheRuleUsageAndTheLiveView() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let hub = try #require(rig.hub)
        try await rig.coordinator.replacePolicy(Policy(rules: [Rule(id: "allow-all", action: .allow)], mode: .silentDeny))
        // Recorded while on: stays readable while off.
        let before = UUID()
        try await rig.admit(before)
        try await rig.report(before, sequence: 1, sent: 1, received: 2, closed: true)
        hub.setRecording(false)
        let isOn = await hub.isRecording()
        #expect(!isOn)
        let during = UUID()
        rig.clock.advance(by: 10)
        try await rig.admit(during)
        try await rig.report(during, sequence: 1, sent: 30, received: 40)
        #expect(rig.verifier.status().reportsChecked == 2, "the verifier compares whatever is recorded")

        let disk = try await onDisk(rig)
        #expect(disk.connections(limit: 10).map(\.connectionID) == [before.uuidString], "no row of the flow while off")
        #expect(disk.counters(.all, scope: .user(rig.user)) == Counters(bytesIn: 42, bytesOut: 31, connections: 2, allowed: 2), "nameless totals")
        #expect(disk.allRuleUsage()["allow-all"]?.matchCount == 2, "rule usage goes on")
        #expect(disk.top(.process, windowSeconds: nil, limit: 10).first?.counters.bytesIn == 2, "only the flow recorded while on is named")
        #expect(disk.destinationCount == 1, "the pair of the flow recorded while on, nothing more")

        // The live view while off: both flows, the totals once.
        let rows = try await hub.connections(userID: rig.user, TrafficConnectionsQuery())
        #expect(Set(rows.map(\.connectionID)) == [before.uuidString, during.uuidString])
        let overview = try await hub.overview(userID: rig.user)
        #expect(overview.all.bytesIn == 42, "the live store's own count of `all` is not added again")
        #expect(overview.activeConnections == 1)
        let top = try await hub.top(userID: rig.user, TrafficTopQuery(dimension: .process, windowSeconds: nil))
        #expect(top.first?.totals.bytesIn == 42)
        let history = try await hub.historySnapshot(userID: rig.user)
        #expect(history.connections.map(\.descriptor.flowID) == [before.uuidString, during.uuidString])
        #expect(history.totalTraffic == TrafficCounter(sent: 31, received: 42))
        let usage = try await hub.ruleUsage(userID: rig.user)
        #expect(usage.first?.matchCount == 2)
    }

    /// The filter reports a connection that is still open again to a new service, so with the history off the saved row and the live one are
    /// the same connection.
    @Test("a connection from before the switch that is seen again while off is one row")
    func aConnectionSeenAgainWhileOffIsOneRow() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let hub = try #require(rig.hub)
        func decide() {
            let flow = Flow(
                id: "f", process: ProcessIdentity(path: "/bin/a"), userID: rig.user, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.7",
                remotePort: 443, timestamp: rig.clock.now())
            let decision = ServiceDecision(flowID: "f", action: .allow, ruleID: nil, reason: "", hideFromMonitor: false)
            hub.decisionMade(DecisionEvent(flow: flow, decision: decision, source: .policy, at: rig.clock.now()))
            hub.recordTraffic(userID: rig.user, flowID: "f", bytesIn: 2, bytesOut: 1, closed: false)
        }
        let start = rig.clock.now()
        decide()
        hub.closeFlows(["f"], userID: rig.user)
        hub.setRecording(false)
        rig.clock.advance(by: 10)
        decide()
        let rows = try await hub.connections(userID: rig.user, TrafficConnectionsQuery())
        #expect(rows.map(\.connectionID) == ["f"])
        #expect(rows.first?.closedAt == nil, "it is open")
        #expect(rows.first?.firstSeen == Int64(start.timeIntervalSince1970))
        #expect(rows.first?.bytesIn == 4)
        let hidden = try await hub.hide(userID: rig.user, flowIDs: ["f"])
        #expect(hidden == 1, "one row is one connection for the person who hides it")
        #expect(try await hub.connections(userID: rig.user, TrafficConnectionsQuery()).isEmpty)
    }

    @Test("switching on again resumes and forgets the live view")
    func switchingOnAgainResumesAndForgetsTheLiveView() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let hub = try #require(rig.hub)
        hub.setRecording(false)
        let off = UUID()
        try await rig.admit(off)
        hub.setRecording(true)
        let on = UUID()
        try await rig.admit(on)
        try await rig.report(on, sequence: 1, sent: 3, received: 4)
        let rows = try await hub.connections(userID: rig.user, TrafficConnectionsQuery())
        #expect(rows.map(\.connectionID) == [on.uuidString], "the memory-only rows are gone, new ones are recorded")
        let disk = try await onDisk(rig)
        #expect(disk.connections(limit: 10).map(\.connectionID) == [on.uuidString])
        #expect(disk.counters(.all, scope: .user(rig.user)).connections == 2, "the flow decided while off is still counted, nameless")
    }

    /// A copy of the store's files opened on its own: what is on disk, not what the hub holds in memory.
    private func onDisk(_ rig: FeedRig) async throws -> TrafficHistory {
        let copy = try scratch.privateDirectory()
        defer { try? FileManager.default.removeItem(at: copy) }
        await rig.hub?.drain()
        let source = rig.directory.appendingPathComponent("traffic")
        for name in try FileManager.default.contentsOfDirectory(atPath: source.path) {
            try FileManager.default.copyItem(at: source.appendingPathComponent(name), to: copy.appendingPathComponent(name))
        }
        let store = try PersistentTrafficHistory(
            directory: copy, key: SymmetricKey(data: Data(repeating: 3, count: 32)), configuration: .allTime, durable: false, clock: { 1_900_000_000 })
        return await store.history
    }

    @Test("provider reports and decisions reach statistics over real XPC")
    func providerReportsAndDecisionsReachStatisticsOverRealXPC() async throws {
        let h = try await ServiceHarness.make(rules: [
            Rule(id: "allow-seven", action: .allow, destination: Destination(.ip, "192.0.2.7")),
            {
                var rule = Rule(id: "deny-nine-hidden", action: .deny, destination: Destination(.ip, "192.0.2.9"))
                rule.hideFromMonitor = true
                return rule
            }()
        ])
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        let allowed = try await h.admit(provider, address: "192.0.2.7")
        #expect(allowed.evaluation.decision?.action == .allow)
        let hidden = try await h.admit(provider, address: "192.0.2.9")
        #expect(hidden.evaluation.decision?.action == .deny)
        let pending = try await h.admit(provider, address: "192.0.2.8")
        #expect(pending.evaluation.state == .pending)
        var recorded = try await h.report(provider, id: allowed.id, disposition: .allow, sequence: 1, sent: 100, received: 200)
        #expect(recorded)
        recorded = try await h.report(provider, id: allowed.id, disposition: .allow, sequence: 2, sent: 150, received: 260)
        #expect(recorded)
        recorded = try await h.report(provider, id: allowed.id, disposition: .allow, sequence: 3, sent: 150, received: 260)  // no new bytes adds nothing
        #expect(recorded)
        recorded = try await h.report(provider, id: hidden.id, disposition: .deny, sequence: 1, sent: 0, received: 0)
        #expect(recorded)

        func query<T: Decodable, Q: Encodable>(
            _ type: T.Type, _ q: Q, _ send: @escaping @Sendable (any AgentRPC, Data, @escaping @Sendable (Data?, String?) -> Void) -> Void
        ) async throws -> T {
            let payload = try WireCoding.encoder.encode(q)
            return try await h.agentDecode(type, agent) { send($0, payload, $1) }
        }
        let processes = try await query([TrafficRank].self, TrafficTopQuery(dimension: .process)) { $0.trafficTop(payload: $1, withReply: $2) }
        #expect(processes.count == 1)
        #expect(processes.first?.name == h.executablePath)
        #expect(processes.first?.totals.bytesIn == 260)
        #expect(processes.first?.totals.bytesOut == 150)
        let domains = try await query([TrafficRank].self, TrafficTopQuery(dimension: .domain)) { $0.trafficTop(payload: $1, withReply: $2) }
        #expect(domains.map(\.name) == ["192.0.2.7"], "without a verified DNS name the address stands in; the hidden flow is not listed")
        let now = Int64(Date().timeIntervalSince1970)
        let series = try await query([TrafficSeriesPoint].self, TrafficSeriesQuery(dimension: .all, from: now - 30, to: now + 1, step: 10)) {
            $0.trafficSeries(payload: $1, withReply: $2)
        }
        #expect(series.reduce(UInt64(0)) { $0 + $1.totals.bytesIn } == 260)
        let rows = try await query([TrafficConnectionRow].self, TrafficConnectionsQuery()) { $0.trafficConnections(payload: $1, withReply: $2) }
        #expect(rows.map(\.connectionID) == [allowed.id.uuidString])
        #expect(rows.first?.ruleID == "allow-seven")
        #expect(rows.first?.remoteAddress == "192.0.2.7")
        #expect(rows.first?.remotePort == 443)
        #expect(rows.first?.direction == .outgoing)
        #expect(rows.first?.transport == .tcp)
        let usage = try await h.agentDecode([RuleUsageEntry].self, agent) { $0.ruleUsage(withReply: $1) }
        #expect(usage.map(\.ruleID) == ["allow-seven", "deny-nine-hidden"])
        #expect(usage.allSatisfy { $0.matchCount == 1 })
        var overview = try await h.agentDecode(TrafficOverview.self, agent) { $0.trafficOverview(withReply: $1) }
        #expect(overview.all.connections == 2)
        #expect(overview.hidden.connections == 1)
        #expect(overview.activeConnections == 1)
        // Explicit hide through the agent: both stores drop the details, totals move to the anonymous bucket.
        let hideBody = try WireCoding.encoder.encode(HideRequest(flowIDs: [allowed.id.uuidString, UUID().uuidString]))
        let result = try await h.agentDecode(HideResult.self, agent) { $0.hideConnections(payload: hideBody, withReply: $1) }
        #expect(result.hiddenInTraffic == 1)
        #expect(result.hiddenInHistory == 1)
        let after = try await query([TrafficConnectionRow].self, TrafficConnectionsQuery()) { $0.trafficConnections(payload: $1, withReply: $2) }
        #expect(after.isEmpty)
        overview = try await h.agentDecode(TrafficOverview.self, agent) { $0.trafficOverview(withReply: $1) }
        #expect(overview.hidden.bytesIn == 260)
        let bad = try WireCoding.encoder.encode(HideRequest(flowIDs: ["not-a-uuid"]))
        do {
            _ = try await h.agentCall(agent) { $0.hideConnections(payload: bad, withReply: $1) }
            Issue.record("Non-canonical ID accepted")
        } catch let error as ServiceReplyError {
            guard case .invalid = error else {
                Issue.record("\(error)")
                return
            }
        }
        // The old hide call works through the same stores.
        let another = try await h.admit(provider, address: "192.0.2.7")
        let anotherReport = try await h.report(provider, id: another.id, disposition: .allow, sequence: 1, sent: 5, received: 6)
        #expect(anotherReport)
        let legacy = try await h.agentCall(agent) { proxy, reply in proxy.hide(flowID: another.id.uuidString) { reply(Data([$0 ? 1 : 0]), nil) } }
        #expect(legacy == Data([1]))
        overview = try await h.agentDecode(TrafficOverview.self, agent) { $0.trafficOverview(withReply: $1) }
        #expect(overview.hidden.bytesIn == 266)
        await h.shutdown()
    }
}
