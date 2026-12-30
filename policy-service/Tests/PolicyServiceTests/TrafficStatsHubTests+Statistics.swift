import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing
import TrafficStats
import TrafficStatsTestSupport

@testable import PolicyService

extension TrafficStatsHubTests {
    func hubFixture(_ clock: MutableClock) throws -> (TrafficStatsHub, URL) {
        let directory = try scratch.privateDirectory()
        return (
            try TrafficStatsHub(
                directory: directory.appendingPathComponent("traffic"), key: SymmetricKey(data: Data(repeating: 4, count: 32)), durable: false,
                clock: clock.clock), directory
        )
    }

    func event(
        _ clock: MutableClock, id: String, user: UInt32, path: String = "/usr/bin/curl", address: String = "192.0.2.1", action: Action = .allow,
        rule: String? = "r1", hide: Bool = false, names: [String]? = nil
    ) -> DecisionEvent {
        var flow = Flow(
            id: id, process: ProcessIdentity(path: path), userID: user, direction: .outgoing, transport: .tcp, remoteAddress: address, remotePort: 443,
            verifiedHostnames: names, timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        flow.loginSessionID = "s"
        return DecisionEvent(
            flow: flow, decision: ServiceDecision(flowID: id, action: action, ruleID: rule, reason: "test", hideFromMonitor: hide), source: .policy,
            at: clock.now)
    }

    @Test("decisions and reports feed per user statistics on the service clock")
    func decisionsAndReportsFeedPerUserStatisticsOnTheServiceClock() async throws {
        let clock = MutableClock()
        let (hub, directory) = try hubFixture(clock)
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = Int64(clock.now.timeIntervalSince1970)
        hub.decisionMade(event(clock, id: "a", user: 501, names: ["www.example.com"]))
        hub.decisionMade(event(clock, id: "b", user: 502, address: "192.0.2.2", action: .deny, rule: "r1"))
        hub.recordTraffic(userID: 501, flowID: "a", bytesIn: 100, bytesOut: 50, closed: false)
        clock.advance(10)
        hub.recordTraffic(userID: 501, flowID: "a", bytesIn: 10, bytesOut: 5, closed: true)
        await hub.drain()

        // Rule usage counts each decision once and merges the users.
        let usage = try await hub.ruleUsage()
        #expect(usage == [RuleUsageEntry(ruleID: "r1", lastMatch: start, matchCount: 2)])
        // Each user sees only their own connections and totals.
        let top501 = try await hub.top(userID: 501, TrafficTopQuery(dimension: .process, windowSeconds: 3600))
        #expect(top501 == [TrafficRank(name: "/usr/bin/curl", totals: TrafficTotals(bytesIn: 110, bytesOut: 55, connections: 1, allowed: 1, denied: 0))])
        let top502 = try await hub.top(userID: 502, TrafficTopQuery(dimension: .process, windowSeconds: nil, metric: .connections))
        #expect(top502.first?.totals == TrafficTotals(bytesIn: 0, bytesOut: 0, connections: 1, allowed: 0, denied: 1))
        let none = try await hub.top(userID: 777, TrafficTopQuery(dimension: .process))
        #expect(none.isEmpty)
        let hosts = try await hub.top(userID: 501, TrafficTopQuery(dimension: .host))
        #expect(hosts.map(\.name) == ["www.example.com"], "verified DNS name is the host; the address is used only without one")
        let domains = try await hub.top(userID: 501, TrafficTopQuery(dimension: .domain))
        #expect(domains.map(\.name) == ["example.com"])
        let rules = try await hub.top(userID: 501, TrafficTopQuery(dimension: .rule))
        #expect(rules.map(\.name) == ["r1"])
        // Time series uses the clock at the moment of each report, not a caller-supplied time.
        let series = try await hub.series(userID: 501, TrafficSeriesQuery(dimension: .all, from: start, to: start + 10, step: 10))
        #expect(series.map(\.start) == [start, start + 10])
        #expect(series[0].totals.bytesIn == 100)
        #expect(series[1].totals.bytesIn == 10)
        let rows = try await hub.connections(userID: 501, TrafficConnectionsQuery())
        #expect(rows.count == 1)
        #expect(rows.first?.connectionID == "a")
        #expect(rows.first?.closedAt == (start + 10))
        #expect(rows.first?.ruleID == "r1")
        #expect(rows.first?.outcome == .allowed)
        var denied = TrafficConnectionsQuery()
        denied.outcome = .denied
        let deniedRows = try await hub.connections(userID: 501, denied)
        #expect(deniedRows.isEmpty)
        let overview = try await hub.overview(userID: 501)
        #expect(overview.all.bytesIn == 110)
        #expect(overview.activeConnections == 0)
        // Bad queries are refused.
        await #expect(throws: (any Error).self, "`all` is not rankable") {
            _ = try await hub.top(userID: 501, TrafficTopQuery(dimension: .all))
        }
        await #expect(throws: (any Error).self, "Unbounded series") {
            _ = try await hub.series(userID: 501, TrafficSeriesQuery(from: 0, to: 1_000_000_000, step: 1))
        }
        await #expect(throws: (any Error).self, "Zero limit") {
            _ = try await hub.top(userID: 501, TrafficTopQuery(dimension: .process, limit: 0))
        }
        // One encrypted store holds both users' partitions; no process name appears in clear.
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("traffic").path).sorted()
        #expect(files == ["traffic.generation", "traffic.log", "traffic.snapshot"])
        let snapshot = try Data(contentsOf: directory.appendingPathComponent("traffic/traffic.snapshot"))
        #expect(!(snapshot.range(of: Data("curl".utf8)) != nil))
    }

    @Test("rule usage is merged for administrators and per user otherwise")
    func ruleUsageIsMergedForAdministratorsAndPerUserOtherwise() async throws {
        let clock = MutableClock()
        let (hub, directory) = try hubFixture(clock)
        defer { try? FileManager.default.removeItem(at: directory) }
        hub.decisionMade(event(clock, id: "a", user: 501, rule: "r1"))
        hub.decisionMade(event(clock, id: "b", user: 502, rule: "r1"))
        hub.decisionMade(event(clock, id: "c", user: 502, rule: "r2"))
        await hub.drain()
        let merged = try await hub.ruleUsage()
        #expect(merged.map { "\($0.ruleID):\($0.matchCount)" } == ["r1:2", "r2:1"])
        let own = try await hub.ruleUsage(userID: 501)
        #expect(own.map { "\($0.ruleID):\($0.matchCount)" } == ["r1:1"])
        let stranger = try await hub.ruleUsage(userID: 777)
        #expect(stranger.isEmpty)
    }

    @Test("restored older statistics are reported not trusted and recording pauses")
    func restoredOlderStatisticsAreReportedNotTrustedAndRecordingPauses() async throws {
        let clock = MutableClock()
        let directory = try scratch.privateDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = SymmetricKey(data: Data(repeating: 4, count: 32))
        let counter = InMemoryGenerationCounter()  // stands in for a counter kept outside the data directory
        let path = directory.appendingPathComponent("traffic")
        let hub = try TrafficStatsHub(directory: path, key: key, durable: false, clock: clock.clock, generationProtection: .custom(counter))
        hub.decisionMade(event(clock, id: "a", user: 501, rule: "r1"))
        await hub.drain()
        let healthy = await hub.status()
        #expect(healthy.state == .ok)
        // A backup of the whole directory, then more activity.
        let backup = directory.appendingPathComponent("backup")
        try FileManager.default.copyItem(at: path, to: backup)
        hub.decisionMade(event(clock, id: "b", user: 501, rule: "r1"))
        hub.recordTraffic(userID: 501, flowID: "b", bytesIn: 5, bytesOut: 5, closed: false)
        await hub.drain()
        // Restoring the whole directory also restores the in-directory counter, but not the outside one.
        try FileManager.default.removeItem(at: path)
        try FileManager.default.copyItem(at: backup, to: path)
        let restored = try TrafficStatsHub(directory: path, key: key, durable: false, clock: clock.clock, generationProtection: .custom(counter))
        let status = await restored.status()
        #expect(status.state == .rollbackDetected)
        #expect((status.recordedGeneration ?? 0) > (status.foundGeneration ?? .max))
        // Queries say why, and new decisions are counted as dropped rather than written into an untrusted store.
        do {
            _ = try await restored.top(userID: 501, TrafficTopQuery(dimension: .process))
            Issue.record("Rolled-back statistics answered")
        } catch ServiceError.statisticsUnavailable(let rollback) { #expect(rollback) }
        #expect(ServiceReplyError.wire(for: ServiceError.statisticsUnavailable(rollback: true)) == "invalid:statistics-rollback-detected")
        restored.decisionMade(event(clock, id: "c", user: 501, rule: "r1"))
        await restored.drain()
        let dropped = await restored.droppedJobs
        #expect(dropped == 1)
        // The person confirms the restore: it opens, and the counter now follows the restored data.
        try await restored.acceptRollback()
        let accepted = await restored.status()
        #expect(accepted.state == .ok)
        let rows = try await restored.connections(userID: 501, TrafficConnectionsQuery())
        #expect(rows.map(\.connectionID) == ["a"])
        // A store that cannot be opened at all (wrong key) is "unavailable", not a crash.
        let wrong = try TrafficStatsHub(
            directory: path, key: SymmetricKey(data: Data(repeating: 9, count: 32)), durable: false, clock: clock.clock, generationProtection: .custom(counter))
        let wrongStatus = await wrong.status()
        #expect(wrongStatus.state == .unavailable)
    }

    @Test("repeated decision still counts the rule once through the fallback")
    func repeatedDecisionStillCountsTheRuleOnceThroughTheFallback() async throws {
        let clock = MutableClock()
        let (hub, directory) = try hubFixture(clock)
        defer { try? FileManager.default.removeItem(at: directory) }
        hub.decisionMade(event(clock, id: "a", user: 501))
        await hub.drain()
        // The open for an already known connection is refused; the match must still be counted exactly once more.
        hub.decisionMade(event(clock, id: "a", user: 501))
        await hub.drain()
        let usage = try await hub.ruleUsage()
        #expect(usage.first?.matchCount == 2)
        let dropped = await hub.droppedJobs
        #expect(dropped == 0)
        let maybeHistory = try await hub.wholeHistory()
        let history = try #require(maybeHistory)
        #expect(history.ruleUsage("r1")?.matchCount == 2)
        #expect(history.connectionCount == 1)
    }

    @Test("hide from monitor rule and explicit hide aggregate without detail")
    func hideFromMonitorRuleAndExplicitHideAggregateWithoutDetail() async throws {
        let clock = MutableClock()
        let (hub, directory) = try hubFixture(clock)
        defer { try? FileManager.default.removeItem(at: directory) }
        hub.decisionMade(event(clock, id: "visible", user: 501, address: "192.0.2.3", rule: "r2"))
        hub.decisionMade(event(clock, id: "secret", user: 501, address: "192.0.2.4", rule: "r3", hide: true))
        hub.recordTraffic(userID: 501, flowID: "visible", bytesIn: 7, bytesOut: 3, closed: false)
        hub.recordTraffic(userID: 501, flowID: "secret", bytesIn: 40, bytesOut: 20, closed: false)
        // The query settles first, so the rule-hidden connection never shows up.
        var rows = try await hub.connections(userID: 501, TrafficConnectionsQuery())
        #expect(rows.map(\.connectionID) == ["visible"])
        var overview = try await hub.overview(userID: 501)
        #expect(overview.hidden.bytesIn == 40)
        #expect(overview.hidden.bytesOut == 20)
        #expect(overview.hidden.connections == 1)
        // Later traffic of the hidden connection still lands in the anonymous total.
        hub.recordTraffic(userID: 501, flowID: "secret", bytesIn: 1, bytesOut: 1, closed: false)
        overview = try await hub.overview(userID: 501)
        #expect(overview.hidden.bytesIn == 41)
        // Another user cannot hide it; the owner can hide their own.
        let foreign = try await hub.hide(userID: 502, flowIDs: ["visible"])
        #expect(foreign == 0)
        let own = try await hub.hide(userID: 501, flowIDs: ["visible", "unknown"])
        #expect(own == 1)
        rows = try await hub.connections(userID: 501, TrafficConnectionsQuery())
        #expect(rows.isEmpty)
        let top = try await hub.top(userID: 501, TrafficTopQuery(dimension: .process, windowSeconds: nil))
        #expect(top.isEmpty, "process series no longer carries the hidden traffic")
    }

    /// BUG-SVC-06: a hide the store cannot write is kept for the next settle, and the connection stays hidden after a restart.
    @Test("a failed hide is retried at the next settle")
    func aFailedHideIsRetriedAtTheNextSettle() async throws {
        let clock = MutableClock()
        let (hub, directory) = try hubFixture(clock)
        let traffic = directory.appendingPathComponent("traffic")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: traffic.path)
            try? FileManager.default.removeItem(at: directory)
        }
        hub.decisionMade(event(clock, id: "visible", user: 501, address: "192.0.2.3"))
        hub.decisionMade(event(clock, id: "secret", user: 501, address: "192.0.2.4", hide: true))
        await hub.drain()
        // The statistics folder cannot take a new snapshot, so the hide cannot be written.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: traffic.path)
        await hub.settle()
        let dropped = await hub.droppedJobs
        #expect(dropped == 1, "the failed hide is counted")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: traffic.path)
        await hub.settle()
        let reopened = try TrafficStatsHub(directory: traffic, key: SymmetricKey(data: Data(repeating: 4, count: 32)), durable: false, clock: clock.clock)
        let rows = try await reopened.connections(userID: 501, TrafficConnectionsQuery())
        #expect(rows.map(\.connectionID) == ["visible"], "the retried hide was written")
    }

    @Test("statistics survive restart and forgotten rules disappear")
    func statisticsSurviveRestartAndForgottenRulesDisappear() async throws {
        let clock = MutableClock()
        let (hub, directory) = try hubFixture(clock)
        defer { try? FileManager.default.removeItem(at: directory) }
        hub.decisionMade(event(clock, id: "a", user: 501, rule: "keep"))
        hub.decisionMade(event(clock, id: "b", user: 501, rule: "gone"))
        hub.recordTraffic(userID: 501, flowID: "a", bytesIn: 9, bytesOut: 1, closed: false)
        hub.forgetRules(["gone"])
        await hub.drain()
        let reopened = try TrafficStatsHub(
            directory: directory.appendingPathComponent("traffic"), key: SymmetricKey(data: Data(repeating: 4, count: 32)), durable: false, clock: clock.clock)
        let usage = try await reopened.ruleUsage()
        #expect(usage.map(\.ruleID) == ["keep"])
        let top = try await reopened.top(userID: 501, TrafficTopQuery(dimension: .process, windowSeconds: nil))
        #expect(top.first?.totals.bytesIn == 9)
        let wrongKey = try TrafficStatsHub(
            directory: directory.appendingPathComponent("traffic"), key: SymmetricKey(data: Data(repeating: 8, count: 32)), durable: false, clock: clock.clock)
        await #expect(throws: (any Error).self, "Wrong key read the statistics") {
            _ = try await wrongKey.top(userID: 501, TrafficTopQuery(dimension: .process))
        }
    }

    /// The range is the client's, and its length used to be worked out before anything checked it, which stopped the service.
    @Test(
        "a series over a range no clock reaches is refused",
        arguments: [
            (Int64.min, Int64.max, Int64.max), (.min, 0, .max), (0, .max, .max), (.max - 1, .max, 1), (0, 60, .max), (.min, .min, 1)
        ])
    func seriesOutsideTimeIsRefused(from: Int64, to: Int64, step: Int64) async throws {
        let directory = try scratch.privateDirectory()
        let hub = try TrafficStatsHub(
            directory: directory.appendingPathComponent("traffic"), key: SymmetricKey(data: Data(repeating: 6, count: 32)), durable: false)
        await #expect(throws: ServiceError.self) { _ = try await hub.series(userID: 501, TrafficSeriesQuery(from: from, to: to, step: step)) }
    }
}
