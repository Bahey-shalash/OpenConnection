import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing

@testable import PolicyService

/// Programs that run as root or under a service account: an administrator sees their rows with their own and needs no setting for it,
/// because nobody logs in as one of them. Anyone else sees their own rows only (invariants.md X27).
extension AgentEndpointIntegrationTests {
    private static let ids = [
        "me": "00000000-0000-4000-8000-000000000001", "root": "00000000-0000-4000-8000-000000000002", "service": "00000000-0000-4000-8000-000000000003",
        "person": "00000000-0000-4000-8000-000000000004"
    ]
    private var person: UInt32 { me &+ 1 }

    /// One reported connection each of this user, root, a service account and another person, who all reached one server; 1, 10, 100 and
    /// 1000 bytes.
    private func seedAccounts(_ h: ServiceHarness) async {
        for (name, user, bytes) in [("me", me, 1), ("root", 0, 10), ("service", 65, 100), ("person", person, 1_000)] as [(String, UInt32, UInt64)] {
            let id = Self.ids[name] ?? ""
            h.hub.decisionMade(decision(id, host: "shared.example", user: user, rule: "r-" + name, address: "192.168.7.7"))
            h.hub.recordReport(userID: user, flowID: id, disposition: .allow, sequence: 1, bytesIn: bytes, bytesOut: 0, closed: false)
        }
        await h.hub.drain()
    }
    private func read<Query: Encodable, Reply: Decodable>(
        _ type: Reply.Type, _ query: Query, _ h: ServiceHarness, _ agent: NSXPCConnection,
        _ send: @escaping (any AgentRPC, Data, @escaping @Sendable (Data?, String?) -> Void) -> Void
    ) async throws -> Reply {
        let payload = try WireCoding.encoder.encode(query)
        return try await h.agentDecode(type, agent) { send($0, payload, $1) }
    }
    /// What each call shows of the four accounts, by the sum of the bytes or the owners of the rows.
    private func seen(_ h: ServiceHarness, others: Bool? = nil) async throws -> (bytes: [String: UInt64], owners: [String: [UInt32?]], rules: [String]) {
        let agent = h.connectAgent()
        var connectionsQuery = TrafficConnectionsQuery()
        connectionsQuery.includeOtherUsers = others
        var pairsQuery = TrafficDestinationsQuery()
        pairsQuery.includeOtherUsers = others
        let rows = try await read([TrafficConnectionRow].self, connectionsQuery, h, agent) { $0.trafficConnections(payload: $1, withReply: $2) }
        let pairs = try await read([TrafficDestinationRow].self, pairsQuery, h, agent) { $0.trafficDestinations?(payload: $1, withReply: $2) }
        var topQuery = TrafficTopQuery(dimension: .process, windowSeconds: nil)
        topQuery.includeOtherUsers = others
        let top = try await read([TrafficRank].self, topQuery, h, agent) { $0.trafficTop(payload: $1, withReply: $2) }
        // The map reads the rows for a short window and the pairs for a long one.
        var maps: [TrafficGeoSummary] = []
        for days in [1, 60] as [Int64] {
            var query = TrafficGeoSummaryQuery()
            query.windowSeconds = days * 86_400
            query.includeOtherUsers = others
            maps.append(try await read(TrafficGeoSummary.self, query, h, agent) { $0.trafficGeoSummary?(payload: $1, withReply: $2) })
        }
        #expect(maps.map(\.totalConnections) == [rows.count, rows.count])
        let now = Int64(Date().timeIntervalSince1970)
        var seriesQuery = TrafficSeriesQuery(dimension: .all, from: now - 300, to: now + 60, step: 10)
        seriesQuery.includeOtherUsers = others
        let series = try await read([TrafficSeriesPoint].self, seriesQuery, h, agent) { $0.trafficSeries(payload: $1, withReply: $2) }
        let overview = try await h.agentDecode(TrafficOverview.self, agent) { $0.trafficOverview(withReply: $1) }
        let news = try await read(TrafficNewActivity.self, TrafficNewActivityQuery(), h, agent) { $0.trafficNewActivity?(payload: $1, withReply: $2) }
        let history = try await h.agentDecode(UserHistorySnapshot.self, agent) { $0.history(withReply: $1) }
        let usage = try await h.agentDecode([RuleUsageEntry].self, agent) { $0.ruleUsage(withReply: $1) }
        #expect(news.programs.first?.newServers.map(\.hosts) == [1], "one server, however many accounts reached it")
        #expect(overview.activeConnections == history.connections.count)
        let seen = try await read(SeenProgramsReply.self, SeenProgramsQuery(), h, agent) { $0.seenPrograms?(payload: $1, withReply: $2) }
        #expect(overview.seenPrograms == seen.revision, "an app knows by it that it can ask, and whether there is anything new")
        return (
            [
                "top": top.reduce(0) { $0 + $1.totals.bytesIn }, "series": series.reduce(0) { $0 + $1.totals.bytesIn }, "overview": overview.all.bytesIn,
                "new": news.programs.flatMap(\.newServers).reduce(0) { $0 + $1.bytesIn }, "history": history.totalTraffic.received,
                "rows": rows.reduce(0) { $0 + $1.bytesIn }, "pairs": pairs.reduce(0) { $0 + $1.bytesIn }
            ],
            [
                "rows": rows.map(\.userID).sorted { ($0 ?? 0) < ($1 ?? 0) }, "pairs": pairs.map(\.userID).sorted { ($0 ?? 0) < ($1 ?? 0) },
                "history": history.connections.map(\.descriptor.userID).sorted()
            ], usage.map(\.ruleID)
        )
    }
    private func showOtherUsers(_ h: ServiceHarness) async throws {
        let current = await h.configuration.settings()
        _ = try await h.configuration.updateSettings(
            SettingsChange(
                expectedRevision: current.revision,
                data: Data(#"{"schema":1,"settings":{"security":{"hideConnectionsFromOtherUsers":false},"monitor":{},"profiles":{}}}"#.utf8)))
    }

    @Test("an administrator sees the system accounts with their own rows, in every call and without a setting")
    func anAdministratorSeesTheSystemAccounts() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        await seedAccounts(h)
        for others in [nil, true] as [Bool?] {
            let seen = try await seen(h, others: others)
            #expect(Set(seen.bytes.values) == [111], "\(seen.bytes)")
            #expect(seen.owners == ["rows": [0, 65, me], "pairs": [0, 65, me], "history": [0, 65, me]])
            #expect(seen.rules == ["r-me", "r-root", "r-service"])
        }
        await h.shutdown()
    }

    @Test("a caller who is not an administrator sees their own rows only")
    func aUserSeesNoSystemAccount() async throws {
        let h = try await ServiceHarness.make(writers: [person])
        defer { Task { await h.shutdown() } }
        await seedAccounts(h)
        try await showOtherUsers(h)
        let seen = try await seen(h, others: true)
        #expect(Set(seen.bytes.values) == [1], "\(seen.bytes)")
        #expect(seen.owners == ["rows": [me], "pairs": [me], "history": [me]])
        #expect(seen.rules == ["r-me"])
        await h.shutdown()
    }

    @Test("the view of all users counts nobody twice")
    func theViewOfAllUsersCountsNobodyTwice() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        await seedAccounts(h)
        try await showOtherUsers(h)
        let seen = try await seen(h, others: true)
        #expect(seen.bytes["rows"] == 1_111)
        #expect(seen.bytes["pairs"] == 1_111)
        #expect(seen.bytes["top"] == 1_111)
        #expect(seen.bytes["series"] == 1_111, "the chart is of the same users as the list above it")
        #expect(seen.owners["rows"] == [0, 65, me, person])
        #expect(seen.bytes["overview"] == 111, "the totals stay the caller's")
        #expect(seen.rules == ["r-me", "r-person", "r-root", "r-service"])
        await h.shutdown()
    }

    @Test("an administrator hides a system program's connection, nobody hides another person's")
    func hidingFollowsWhatIsSeen() async throws {
        func hide(_ h: ServiceHarness) async throws -> Int {
            try await read(HideResult.self, HideRequest(flowIDs: Self.ids.values.sorted()), h, h.connectAgent()) {
                $0.hideConnections(payload: $1, withReply: $2)
            }.hiddenInTraffic
        }
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        await seedAccounts(h)
        #expect(try await hide(h) == 3)
        #expect(try await h.hub.connections(viewer: me, includeOtherUsers: true, TrafficConnectionsQuery()).map(\.userID) == [person])
        await h.shutdown()

        let user = try await ServiceHarness.make(writers: [person])
        defer { Task { await user.shutdown() } }
        await seedAccounts(user)
        #expect(try await hide(user) == 1)
        await user.shutdown()
    }
}
