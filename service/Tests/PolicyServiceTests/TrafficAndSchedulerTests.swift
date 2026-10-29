import XCTest
import Foundation
import CryptoKit
import PolicyCore
import TrafficStats
@testable import PolicyService
import PolicyWire

private final class EventRecorder: DecisionObserver, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [DecisionEvent] = []
    func decisionMade(_ event: DecisionEvent) {
        lock.lock()
        stored.append(event)
        lock.unlock()
    }
    var events: [DecisionEvent] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

final class TrafficAndSchedulerTests: XCTestCase, @unchecked Sendable {
    private func hubFixture(_ clock: MutableClock) throws -> (TrafficStatsHub, URL) {
        let directory = try makeTestDirectory()
        return (
            try TrafficStatsHub(
                directory: directory.appendingPathComponent("traffic"), key: SymmetricKey(data: Data(repeating: 4, count: 32)), durable: false,
                clock: clock.clock), directory
        )
    }
    private func event(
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

    func testDecisionsAndReportsFeedPerUserStatisticsOnTheServiceClock() async throws {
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
        XCTAssertEqual(usage, [RuleUsageEntry(ruleID: "r1", lastMatch: start, matchCount: 2)])
        // Each user sees only their own connections and totals.
        let top501 = try await hub.top(userID: 501, TrafficTopQuery(dimension: .process, windowSeconds: 3600))
        XCTAssertEqual(top501, [TrafficRank(name: "/usr/bin/curl", totals: TrafficTotals(bytesIn: 110, bytesOut: 55, connections: 1, allowed: 1, denied: 0))])
        let top502 = try await hub.top(userID: 502, TrafficTopQuery(dimension: .process, windowSeconds: nil, metric: .connections))
        XCTAssertEqual(top502.first?.totals, TrafficTotals(bytesIn: 0, bytesOut: 0, connections: 1, allowed: 0, denied: 1))
        let none = try await hub.top(userID: 777, TrafficTopQuery(dimension: .process))
        XCTAssertTrue(none.isEmpty)
        let hosts = try await hub.top(userID: 501, TrafficTopQuery(dimension: .host))
        XCTAssertEqual(hosts.map(\.name), ["www.example.com"], "verified DNS name is the host; the address is used only without one")
        let domains = try await hub.top(userID: 501, TrafficTopQuery(dimension: .domain))
        XCTAssertEqual(domains.map(\.name), ["example.com"])
        let rules = try await hub.top(userID: 501, TrafficTopQuery(dimension: .rule))
        XCTAssertEqual(rules.map(\.name), ["r1"])
        // Time series uses the clock at the moment of each report, not a caller-supplied time.
        let series = try await hub.series(userID: 501, TrafficSeriesQuery(dimension: .all, from: start, to: start + 10, step: 10))
        XCTAssertEqual(series.map(\.start), [start, start + 10])
        XCTAssertEqual(series[0].totals.bytesIn, 100)
        XCTAssertEqual(series[1].totals.bytesIn, 10)
        let rows = try await hub.connections(userID: 501, TrafficConnectionsQuery())
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.connectionID, "a")
        XCTAssertEqual(rows.first?.closedAt, start + 10)
        XCTAssertEqual(rows.first?.ruleID, "r1")
        XCTAssertEqual(rows.first?.outcome, .allowed)
        var denied = TrafficConnectionsQuery()
        denied.outcome = .denied
        let deniedRows = try await hub.connections(userID: 501, denied)
        XCTAssertTrue(deniedRows.isEmpty)
        let overview = try await hub.overview(userID: 501)
        XCTAssertEqual(overview.all.bytesIn, 110)
        XCTAssertEqual(overview.activeConnections, 0)
        // Bad queries are refused.
        do {
            _ = try await hub.top(userID: 501, TrafficTopQuery(dimension: .all))
            XCTFail("`all` is not rankable")
        } catch {}
        do {
            _ = try await hub.series(userID: 501, TrafficSeriesQuery(from: 0, to: 1_000_000_000, step: 1))
            XCTFail("Unbounded series")
        } catch {}
        do {
            _ = try await hub.top(userID: 501, TrafficTopQuery(dimension: .process, limit: 0))
            XCTFail("Zero limit")
        } catch {}
        // One encrypted store holds both users' partitions; no process name appears in clear.
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("traffic").path).sorted()
        XCTAssertEqual(files, ["traffic.generation", "traffic.log", "traffic.snapshot"])
        let snapshot = try Data(contentsOf: directory.appendingPathComponent("traffic/traffic.snapshot"))
        XCTAssertFalse(snapshot.range(of: Data("curl".utf8)) != nil)
    }

    func testRuleUsageIsMergedForAdministratorsAndPerUserOtherwise() async throws {
        let clock = MutableClock()
        let (hub, directory) = try hubFixture(clock)
        defer { try? FileManager.default.removeItem(at: directory) }
        hub.decisionMade(event(clock, id: "a", user: 501, rule: "r1"))
        hub.decisionMade(event(clock, id: "b", user: 502, rule: "r1"))
        hub.decisionMade(event(clock, id: "c", user: 502, rule: "r2"))
        await hub.drain()
        let merged = try await hub.ruleUsage()
        XCTAssertEqual(merged.map { "\($0.ruleID):\($0.matchCount)" }, ["r1:2", "r2:1"])
        let own = try await hub.ruleUsage(userID: 501)
        XCTAssertEqual(own.map { "\($0.ruleID):\($0.matchCount)" }, ["r1:1"])
        let stranger = try await hub.ruleUsage(userID: 777)
        XCTAssertTrue(stranger.isEmpty)
    }

    func testRestoredOlderStatisticsAreReportedNotTrustedAndRecordingPauses() async throws {
        let clock = MutableClock()
        let directory = try makeTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = SymmetricKey(data: Data(repeating: 4, count: 32))
        let counter = InMemoryGenerationCounter()  // stands in for a counter kept outside the data directory
        let path = directory.appendingPathComponent("traffic")
        let hub = try TrafficStatsHub(directory: path, key: key, durable: false, clock: clock.clock, generationProtection: .custom(counter))
        hub.decisionMade(event(clock, id: "a", user: 501, rule: "r1"))
        await hub.drain()
        let healthy = await hub.status()
        XCTAssertEqual(healthy.state, .ok)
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
        XCTAssertEqual(status.state, .rollbackDetected)
        XCTAssertGreaterThan(status.recordedGeneration ?? 0, status.foundGeneration ?? .max)
        // Queries say why, and new decisions are counted as dropped rather than written into an untrusted store.
        do {
            _ = try await restored.top(userID: 501, TrafficTopQuery(dimension: .process))
            XCTFail("Rolled-back statistics answered")
        } catch ServiceError.statisticsUnavailable(let rollback) { XCTAssertTrue(rollback) }
        XCTAssertEqual(ServiceReplyError.wire(for: ServiceError.statisticsUnavailable(rollback: true)), "invalid:statistics-rollback-detected")
        restored.decisionMade(event(clock, id: "c", user: 501, rule: "r1"))
        await restored.drain()
        let dropped = await restored.droppedJobs
        XCTAssertEqual(dropped, 1)
        // The person confirms the restore: it opens, and the counter now follows the restored data.
        try await restored.acceptRollback()
        let accepted = await restored.status()
        XCTAssertEqual(accepted.state, .ok)
        let rows = try await restored.connections(userID: 501, TrafficConnectionsQuery())
        XCTAssertEqual(rows.map(\.connectionID), ["a"])
        // A store that cannot be opened at all (wrong key) is "unavailable", not a crash.
        let wrong = try TrafficStatsHub(
            directory: path, key: SymmetricKey(data: Data(repeating: 9, count: 32)), durable: false, clock: clock.clock, generationProtection: .custom(counter))
        let wrongStatus = await wrong.status()
        XCTAssertEqual(wrongStatus.state, .unavailable)
    }

    func testRepeatedDecisionStillCountsTheRuleOnceThroughTheFallback() async throws {
        let clock = MutableClock()
        let (hub, directory) = try hubFixture(clock)
        defer { try? FileManager.default.removeItem(at: directory) }
        hub.decisionMade(event(clock, id: "a", user: 501))
        await hub.drain()
        // The open for an already known connection is refused; the match must still be counted exactly once more.
        hub.decisionMade(event(clock, id: "a", user: 501))
        await hub.drain()
        let usage = try await hub.ruleUsage()
        XCTAssertEqual(usage.first?.matchCount, 2)
        let dropped = await hub.droppedJobs
        XCTAssertEqual(dropped, 0)
        let maybeHistory = try await hub.history(userID: 501)
        let history = try XCTUnwrap(maybeHistory)
        XCTAssertEqual(history.ruleUsage("r1")?.matchCount, 2)
        XCTAssertEqual(history.connectionCount, 1)
    }

    func testHideFromMonitorRuleAndExplicitHideAggregateWithoutDetail() async throws {
        let clock = MutableClock()
        let (hub, directory) = try hubFixture(clock)
        defer { try? FileManager.default.removeItem(at: directory) }
        hub.decisionMade(event(clock, id: "visible", user: 501, address: "192.0.2.3", rule: "r2"))
        hub.decisionMade(event(clock, id: "secret", user: 501, address: "192.0.2.4", rule: "r3", hide: true))
        hub.recordTraffic(userID: 501, flowID: "visible", bytesIn: 7, bytesOut: 3, closed: false)
        hub.recordTraffic(userID: 501, flowID: "secret", bytesIn: 40, bytesOut: 20, closed: false)
        // The query settles first, so the rule-hidden connection never shows up.
        var rows = try await hub.connections(userID: 501, TrafficConnectionsQuery())
        XCTAssertEqual(rows.map(\.connectionID), ["visible"])
        var overview = try await hub.overview(userID: 501)
        XCTAssertEqual(overview.hidden.bytesIn, 40)
        XCTAssertEqual(overview.hidden.bytesOut, 20)
        XCTAssertEqual(overview.hidden.connections, 1)
        // Later traffic of the hidden connection still lands in the anonymous total.
        hub.recordTraffic(userID: 501, flowID: "secret", bytesIn: 1, bytesOut: 1, closed: false)
        overview = try await hub.overview(userID: 501)
        XCTAssertEqual(overview.hidden.bytesIn, 41)
        // Another user cannot hide it; the owner can hide their own.
        let foreign = try await hub.hide(userID: 502, flowIDs: ["visible"])
        XCTAssertEqual(foreign, 0)
        let own = try await hub.hide(userID: 501, flowIDs: ["visible", "unknown"])
        XCTAssertEqual(own, 1)
        rows = try await hub.connections(userID: 501, TrafficConnectionsQuery())
        XCTAssertTrue(rows.isEmpty)
        let top = try await hub.top(userID: 501, TrafficTopQuery(dimension: .process, windowSeconds: nil))
        XCTAssertTrue(top.isEmpty, "process series no longer carries the hidden traffic")
    }

    /// BUG-SVC-06: a hide the store cannot write is kept for the next settle, and the connection stays hidden after a restart.
    func testAFailedHideIsRetriedAtTheNextSettle() async throws {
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
        XCTAssertEqual(dropped, 1, "the failed hide is counted")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: traffic.path)
        await hub.settle()
        let reopened = try TrafficStatsHub(directory: traffic, key: SymmetricKey(data: Data(repeating: 4, count: 32)), durable: false, clock: clock.clock)
        let rows = try await reopened.connections(userID: 501, TrafficConnectionsQuery())
        XCTAssertEqual(rows.map(\.connectionID), ["visible"], "the retried hide was written")
    }

    func testStatisticsSurviveRestartAndForgottenRulesDisappear() async throws {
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
        XCTAssertEqual(usage.map(\.ruleID), ["keep"])
        let top = try await reopened.top(userID: 501, TrafficTopQuery(dimension: .process, windowSeconds: nil))
        XCTAssertEqual(top.first?.totals.bytesIn, 9)
        let wrongKey = try TrafficStatsHub(
            directory: directory.appendingPathComponent("traffic"), key: SymmetricKey(data: Data(repeating: 8, count: 32)), durable: false, clock: clock.clock)
        do {
            _ = try await wrongKey.top(userID: 501, TrafficTopQuery(dimension: .process))
            XCTFail("Wrong key read the statistics")
        } catch {}
    }

    func testProviderReportsAndDecisionsReachStatisticsOverRealXPC() async throws {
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
        XCTAssertEqual(allowed.evaluation.decision?.action, .allow)
        let hidden = try await h.admit(provider, address: "192.0.2.9")
        XCTAssertEqual(hidden.evaluation.decision?.action, .deny)
        let pending = try await h.admit(provider, address: "192.0.2.8")
        XCTAssertEqual(pending.evaluation.state, .pending)
        var recorded = try await h.report(provider, id: allowed.id, disposition: .allow, sequence: 1, sent: 100, received: 200)
        XCTAssertTrue(recorded)
        recorded = try await h.report(provider, id: allowed.id, disposition: .allow, sequence: 2, sent: 150, received: 260)
        XCTAssertTrue(recorded)
        recorded = try await h.report(provider, id: allowed.id, disposition: .allow, sequence: 3, sent: 150, received: 260)  // no new bytes adds nothing
        XCTAssertTrue(recorded)
        recorded = try await h.report(provider, id: hidden.id, disposition: .deny, sequence: 1, sent: 0, received: 0)
        XCTAssertTrue(recorded)

        func query<T: Decodable, Q: Encodable>(
            _ type: T.Type, _ q: Q, _ send: @escaping @Sendable (any AgentRPC, Data, @escaping @Sendable (Data?, String?) -> Void) -> Void
        ) async throws -> T {
            let payload = try WireCoding.encoder.encode(q)
            return try await h.agentDecode(type, agent) { send($0, payload, $1) }
        }
        let processes = try await query([TrafficRank].self, TrafficTopQuery(dimension: .process)) { $0.trafficTop(payload: $1, withReply: $2) }
        XCTAssertEqual(processes.count, 1)
        XCTAssertEqual(processes.first?.name, h.executablePath)
        XCTAssertEqual(processes.first?.totals.bytesIn, 260)
        XCTAssertEqual(processes.first?.totals.bytesOut, 150)
        let domains = try await query([TrafficRank].self, TrafficTopQuery(dimension: .domain)) { $0.trafficTop(payload: $1, withReply: $2) }
        XCTAssertEqual(domains.map(\.name), ["192.0.2.7"], "without a verified DNS name the address stands in; the hidden flow is not listed")
        let now = Int64(Date().timeIntervalSince1970)
        let series = try await query([TrafficSeriesPoint].self, TrafficSeriesQuery(dimension: .all, from: now - 30, to: now + 1, step: 10)) {
            $0.trafficSeries(payload: $1, withReply: $2)
        }
        XCTAssertEqual(series.reduce(UInt64(0)) { $0 + $1.totals.bytesIn }, 260)
        let rows = try await query([TrafficConnectionRow].self, TrafficConnectionsQuery()) { $0.trafficConnections(payload: $1, withReply: $2) }
        XCTAssertEqual(rows.map(\.connectionID), [allowed.id.uuidString])
        XCTAssertEqual(rows.first?.ruleID, "allow-seven")
        XCTAssertEqual(rows.first?.remoteAddress, "192.0.2.7")
        XCTAssertEqual(rows.first?.remotePort, 443)
        let usage = try await h.agentDecode([RuleUsageEntry].self, agent) { $0.ruleUsage(withReply: $1) }
        XCTAssertEqual(usage.map(\.ruleID), ["allow-seven", "deny-nine-hidden"])
        XCTAssertTrue(usage.allSatisfy { $0.matchCount == 1 })
        var overview = try await h.agentDecode(TrafficOverview.self, agent) { $0.trafficOverview(withReply: $1) }
        XCTAssertEqual(overview.all.connections, 2)
        XCTAssertEqual(overview.hidden.connections, 1)
        XCTAssertEqual(overview.activeConnections, 1)
        // Explicit hide through the agent: both stores drop the details, totals move to the anonymous bucket.
        let hideBody = try WireCoding.encoder.encode(HideRequest(flowIDs: [allowed.id.uuidString, UUID().uuidString]))
        let result = try await h.agentDecode(HideResult.self, agent) { $0.hideConnections(payload: hideBody, withReply: $1) }
        XCTAssertEqual(result.hiddenInTraffic, 1)
        XCTAssertEqual(result.hiddenInHistory, 1)
        let after = try await query([TrafficConnectionRow].self, TrafficConnectionsQuery()) { $0.trafficConnections(payload: $1, withReply: $2) }
        XCTAssertTrue(after.isEmpty)
        overview = try await h.agentDecode(TrafficOverview.self, agent) { $0.trafficOverview(withReply: $1) }
        XCTAssertEqual(overview.hidden.bytesIn, 260)
        let bad = try WireCoding.encoder.encode(HideRequest(flowIDs: ["not-a-uuid"]))
        do {
            _ = try await h.agentCall(agent) { $0.hideConnections(payload: bad, withReply: $1) }
            XCTFail("Non-canonical ID accepted")
        } catch let error as ServiceReplyError { guard case .invalid = error else { return XCTFail("\(error)") } }
        // The old hide call works through the same stores.
        let another = try await h.admit(provider, address: "192.0.2.7")
        let anotherReport = try await h.report(provider, id: another.id, disposition: .allow, sequence: 1, sent: 5, received: 6)
        XCTAssertTrue(anotherReport)
        let legacy = try await h.agentCall(agent) { proxy, reply in proxy.hide(flowID: another.id.uuidString) { reply(Data([$0 ? 1 : 0]), nil) } }
        XCTAssertEqual(legacy, Data([1]))
        overview = try await h.agentDecode(TrafficOverview.self, agent) { $0.trafficOverview(withReply: $1) }
        XCTAssertEqual(overview.hidden.bytesIn, 266)
        await h.shutdown()
    }

    func testPromptDeadlinesExpireOnTheServiceClockWithoutAnyRPC() async throws {
        let clock = MutableClock()
        let recorder = EventRecorder()
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []), askDuration: 30, clock: clock.clock, observer: recorder)
        var flow = Flow(
            id: "slow", process: ProcessIdentity(path: "/usr/bin/curl"), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1",
            remotePort: 443, timestamp: clock.now)
        flow.loginSessionID = "s"
        guard case .pending = try await coordinator.evaluate(flow, principal: AgentPrincipal(userID: 501, sessionID: "s")) else {
            return XCTFail("Expected a prompt")
        }
        let next = await coordinator.nextDeadline()
        XCTAssertEqual(next, clock.now.addingTimeInterval(30))
        let ticker = ServiceTicker.expiry(of: coordinator, interval: 1, clock: clock.clock)
        await ticker.start()
        // The first tick runs at once; then the loop sleeps for one interval of elapsed time.
        await clock.manual.waitForSleepers(1)
        var pendingCount = await coordinator.pendingCount
        XCTAssertEqual(pendingCount, 1, "not yet expired")
        var ticks = await ticker.tickCount
        XCTAssertEqual(ticks, 1)
        clock.advance(0.5)
        XCTAssertEqual(clock.manual.sleeperCount, 1, "half an interval wakes nothing")
        clock.advance(28.5)
        await clock.manual.waitForSleepers(1)
        pendingCount = await coordinator.pendingCount
        XCTAssertEqual(pendingCount, 1, "deadline is inclusive at 30 s only after the clock reaches it")
        ticks = await ticker.tickCount
        XCTAssertEqual(ticks, 2, "one tick per wake, however far the clock jumped")
        clock.advance(1.5)
        await clock.manual.waitForSleepers(1)
        pendingCount = await coordinator.pendingCount
        XCTAssertEqual(pendingCount, 0, "the scheduler expired the prompt with no RPC")
        XCTAssertEqual(recorder.events.map(\.source), [.promptExpired])
        XCTAssertEqual(recorder.events.first?.decision.action, .deny)
        ticks = await ticker.tickCount
        XCTAssertEqual(ticks, 3)
        await ticker.stop()
        let running = await ticker.isRunning
        XCTAssertFalse(running)
        XCTAssertEqual(clock.manual.sleeperCount, 0, "stop cancels the pending sleep")
    }

    /// The gap between ticks is elapsed time: setting the wall clock back neither stalls the loop nor fires it early.
    func testTickerIntervalIgnoresWallClockChanges() async throws {
        let clock = MutableClock()
        let ticker = ServiceTicker(interval: 10, clock: clock.clock) { _ in }
        await ticker.start()
        await clock.manual.waitForSleepers(1)
        clock.manual.setWallClock(to: clock.now.addingTimeInterval(-3600))
        XCTAssertEqual(clock.manual.sleeperCount, 1, "a wall-clock step does not wake the loop")
        clock.advance(10)
        await clock.manual.waitForSleepers(1)
        let ticks = await ticker.tickCount
        XCTAssertEqual(ticks, 2, "the loop ticks after ten seconds of elapsed time")
        await ticker.stop()
    }

    func testReplaceGroupRulesKeepsUserStateAndOtherGroups() async throws {
        let h = try await ServiceHarness.make(rules: [Rule(id: "mine", action: .allow, destination: Destination(.ip, "192.0.2.1"))])
        defer { Task { await h.shutdown() } }
        func deny(_ domain: String) -> Rule { Rule(id: "sub-\(domain)", action: .deny, destination: Destination(.domain, domain)) }
        do {
            _ = try await h.configuration.replaceGroupRules(groupID: "feed", rules: [deny("a.example")])
            XCTFail("Missing group without a template")
        } catch {}
        var revision = try await h.configuration.replaceGroupRules(
            groupID: "feed", rules: [deny("a.example"), deny("b.example")], creating: RuleGroup(id: "feed", isBlocklist: true))
        XCTAssertEqual(revision, 2)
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
        XCTAssertEqual(revision, 4)
        let result = await h.configuration.snapshot()
        let feed = result.configuration.policy.rules.filter { $0.groupID == "feed" }
        XCTAssertEqual(feed.map(\.id).sorted(), ["sub-a.example", "sub-c.example"])
        XCTAssertEqual(feed.first { $0.id == "sub-a.example" }?.enabled, false)
        XCTAssertNil(feed.first { $0.id == "sub-c.example" }?.enabled)
        XCTAssertEqual(result.configuration.policy.groups?.first { $0.id == "feed" }?.enabled, false)
        XCTAssertEqual(result.configuration.policy.groups?.first { $0.id == "feed" }?.name, "Feed")
        XCTAssertTrue(result.configuration.policy.rules.contains { $0.id == "mine" })
        await h.shutdown()
    }
}
