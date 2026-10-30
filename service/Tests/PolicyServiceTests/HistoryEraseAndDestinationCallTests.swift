import CryptoKit
import Foundation
import PolicyCore
import ProcessIdentityBoundary
import TrafficStats
import XCTest

@testable import PolicyService
import PolicyWire

/// The two optional agent calls of the one history store, over real code-pinned XPC (history-store-design.md, section 5): the
/// destination list, authorized like the connection list, and the history erase, for writers only.
final class HistoryEraseAndDestinationCallTests: XCTestCase, @unchecked Sendable {
    private let me = geteuid()

    private func decision(_ id: String, host: String, user: UInt32? = nil, rule: String? = nil, address: String = "198.51.100.7") -> DecisionEvent {
        var flow = Flow(
            id: id, process: ProcessIdentity(path: "/usr/bin/curl"), userID: user ?? me, direction: .outgoing, transport: .tcp, remoteAddress: address,
            remotePort: 443, verifiedHostnames: [host], timestamp: Date())
        flow.loginSessionID = "s"
        return DecisionEvent(
            flow: flow, decision: ServiceDecision(flowID: id, action: .allow, ruleID: rule, reason: "t", hideFromMonitor: false), source: .policy, at: Date())
    }

    /// Two programs' worth of history: two pairs of this user, one of another user, rule usage of two rules, a hidden-free total.
    private func seed(_ h: ServiceHarness) async {
        h.hub.decisionMade(decision("c1", host: "a.example", rule: "r1"))
        h.hub.recordTraffic(userID: me, flowID: "c1", bytesIn: 300, bytesOut: 30, closed: true)
        h.hub.decisionMade(decision("c2", host: "b.example", rule: "r2"))
        h.hub.decisionMade(decision("x1", host: "a.example", user: me &+ 1))
        h.hub.recordTraffic(userID: me &+ 1, flowID: "x1", bytesIn: 99_999, bytesOut: 0, closed: false)
        await h.hub.drain()
    }

    private func destinations(_ h: ServiceHarness, _ agent: NSXPCConnection, _ change: (inout TrafficDestinationsQuery) -> Void = { _ in }) async throws
        -> [TrafficDestinationRow]
    {
        var query = TrafficDestinationsQuery()
        change(&query)
        let payload = try WireCoding.encoder.encode(query)
        return try await h.agentDecode([TrafficDestinationRow].self, agent) { $0.trafficDestinations?(payload: payload, withReply: $1) }
    }

    private func erase(_ h: ServiceHarness, _ agent: NSXPCConnection, includeRuleUsage: Bool? = nil) async throws -> EraseHistoryResult {
        let payload = try WireCoding.encoder.encode(EraseHistoryRequest(includeRuleUsage: includeRuleUsage))
        return try await h.agentDecode(EraseHistoryResult.self, agent) { $0.eraseHistory?(payload: payload, withReply: $1) }
    }

    // MARK: the destination list

    func testAUserWhoIsNotAWriterListsTheirOwnPairsOnly() async throws {
        let h = try await ServiceHarness.make(writers: [me &+ 1])
        defer { Task { await h.shutdown() } }
        await seed(h)
        let agent = h.connectAgent()
        let rows = try await destinations(h, agent)
        XCTAssertEqual(Set(rows.map(\.host)), ["a.example", "b.example"])
        XCTAssertTrue(rows.allSatisfy { $0.userID == me })
        XCTAssertEqual(rows.first { $0.host == "a.example" }?.bytesIn, 300, "the other user's 99999 bytes are not in it")
        let asked = try await destinations(h, agent) { $0.includeOtherUsers = true }
        XCTAssertEqual(asked.count, 2, "a user who is not a writer is never shown others")
        let program = try await destinations(h, agent) {
            $0.process = "/usr/bin/curl"
            $0.hostContains = "b."
            $0.outcome = .allowed
            $0.windowSeconds = 3_600
        }
        XCTAssertEqual(program.map(\.host), ["b.example"])
        await h.shutdown()
    }

    func testAWriterSeesOtherUsersPairsOnlyWhileTheSettingAllows() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        await seed(h)
        let agent = h.connectAgent()
        let hidden = try await destinations(h, agent) { $0.includeOtherUsers = true }
        XCTAssertEqual(hidden.count, 2, "\"Hide my connections from other users\" is on by default")
        let current = await h.configuration.settings()
        _ = try await h.configuration.updateSettings(
            SettingsChange(
                expectedRevision: current.revision,
                data: Data(#"{"schema":1,"settings":{"security":{"hideConnectionsFromOtherUsers":false},"monitor":{},"profiles":{}}}"#.utf8)))
        let all = try await destinations(h, agent) { $0.includeOtherUsers = true }
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(all.first { $0.userID == me &+ 1 }?.bytesIn, 99_999)
        await h.shutdown()
    }

    func testBadAndMalformedDestinationQueriesAnswerInvalid() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        do {
            _ = try await destinations(h, agent) { $0.limit = 0 }
            XCTFail("limit 0 accepted")
        } catch { XCTAssertEqual(error as? ServiceReplyError, .invalid("Invalid destination query")) }
        do {
            _ = try await h.agentCall(agent) { $0.trafficDestinations?(payload: Data("[]".utf8), withReply: $1) }
            XCTFail("a malformed request accepted")
        } catch { XCTAssertEqual(error as? ServiceReplyError, .invalid("Malformed request")) }
        await h.shutdown()
    }

    // MARK: erasing

    func testOnlyAWriterMayEraseAndTheOriginGateApplies() async throws {
        let user = try await ServiceHarness.make(writers: [me &+ 1])
        defer { Task { await user.shutdown() } }
        await seed(user)
        do {
            _ = try await erase(user, user.connectAgent())
            XCTFail("a user who is not a writer erased the history")
        } catch { XCTAssertEqual(error as? ServiceReplyError, .unauthorized) }
        let kept = try await user.hub.connections(userID: me, TrafficConnectionsQuery())
        XCTAssertEqual(kept.count, 2, "nothing was erased")
        await user.shutdown()

        let terminal = try await ServiceHarness.make(origin: .terminal)
        defer { Task { await terminal.shutdown() } }
        await seed(terminal)
        do {
            _ = try await erase(terminal, terminal.connectAgent())
            XCTFail("a writer's call from a terminal needs \"Allow access via Terminal\"")
        } catch { XCTAssertEqual(error as? ServiceReplyError, .unauthorized) }
        let still = try await terminal.hub.connections(userID: me, TrafficConnectionsQuery())
        XCTAssertEqual(still.count, 2)
        await terminal.shutdown()
    }

    func testAWriterErasesEveryonesHistoryAndTheRuleUsageStays() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        await seed(h)
        let agent = h.connectAgent()
        let before = await h.hub.status().generation ?? 0
        let result = try await erase(h, agent)
        XCTAssertEqual(result.connections, 3, "two of this user and one of another")
        XCTAssertEqual(result.destinations, 3)
        XCTAssertEqual(result.ruleUsage, 0)
        XCTAssertGreaterThan(result.generation, before)
        let status = await h.hub.status()
        XCTAssertEqual(status.generation, result.generation, "committed before the reply")
        let rows = try await h.agentDecode([TrafficConnectionRow].self, agent) {
            $0.trafficConnections(payload: (try? WireCoding.encoder.encode(TrafficConnectionsQuery())) ?? Data(), withReply: $1)
        }
        XCTAssertTrue(rows.isEmpty)
        let listed = try await destinations(h, agent)
        XCTAssertTrue(listed.isEmpty)
        let overview = try await h.agentDecode(TrafficOverview.self, agent) { $0.trafficOverview(withReply: $1) }
        XCTAssertEqual(overview.all.bytesIn, 0)
        let top = try await h.hub.top(userID: me, TrafficTopQuery(dimension: .process, windowSeconds: nil))
        XCTAssertTrue(top.isEmpty)
        let usage = try await h.agentDecode([RuleUsageEntry].self, agent) { $0.ruleUsage(withReply: $1) }
        XCTAssertEqual(usage.map(\.ruleID).sorted(), ["r1", "r2"], "rule usage is kept unless the request asks for it")
        let history = try await h.agentDecode(UserHistorySnapshot.self, agent) { $0.history(withReply: $1) }
        XCTAssertTrue(history.connections.isEmpty)
        // Recording goes on.
        h.hub.decisionMade(decision("c9", host: "new.example"))
        await h.hub.drain()
        let after = try await destinations(h, agent)
        XCTAssertEqual(after.map(\.host), ["new.example"])
        await h.shutdown()
    }

    func testTheRequestCanEraseTheRuleUsageToo() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        await seed(h)
        let agent = h.connectAgent()
        let result = try await erase(h, agent, includeRuleUsage: true)
        XCTAssertEqual(result.ruleUsage, 2)
        let usage = try await h.agentDecode([RuleUsageEntry].self, agent) { $0.ruleUsage(withReply: $1) }
        XCTAssertTrue(usage.isEmpty)
        await h.shutdown()
    }

    func testAfterTheEraseAndARestartNothingIsLeftExceptWhatWasKept() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        await seed(h)
        _ = try await erase(h, h.connectAgent())
        let copy = try makeTestDirectory()
        defer { try? FileManager.default.removeItem(at: copy) }
        let source = h.directory.appendingPathComponent("traffic")
        for name in try FileManager.default.contentsOfDirectory(atPath: source.path) {
            try FileManager.default.copyItem(at: source.appendingPathComponent(name), to: copy.appendingPathComponent(name))
        }
        let reopened = try PersistentTrafficHistory(
            directory: copy, key: SymmetricKey(data: Data(repeating: 5, count: 32)), configuration: .allTime, durable: false, clock: { 1_900_000_000 })
        let state = await reopened.history
        XCTAssertEqual(state.connectionCount, 0)
        XCTAssertEqual(state.destinationCount, 0)
        XCTAssertEqual(state.counters(.all), Counters())
        XCTAssertTrue(state.top(.process, windowSeconds: nil).isEmpty)
        XCTAssertEqual(state.allRuleUsage().keys.sorted(), ["r1", "r2"])
        XCTAssertTrue(state.top(.host, windowSeconds: nil).isEmpty, "no server name is left")
        XCTAssertTrue(state.top(.rule, windowSeconds: 1_000_000_000).isEmpty)
        await h.shutdown()
    }

    func testTheEraseAlsoClearsTheMemoryOnlyViewWhileRecordingIsOff() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        h.hub.setRecording(false)
        h.hub.decisionMade(decision("m1", host: "mem.example"))
        await h.hub.drain()
        let live = try await h.hub.connections(userID: me, TrafficConnectionsQuery())
        XCTAssertEqual(live.count, 1, "the live view holds it")
        _ = try await erase(h, h.connectAgent())
        let gone = try await h.hub.connections(userID: me, TrafficConnectionsQuery())
        XCTAssertTrue(gone.isEmpty)
        let recording = await h.hub.isRecording()
        XCTAssertFalse(recording, "the switch stays as it was")
        await h.shutdown()
    }

    // MARK: without a store, and an unusable one

    func testBothCallsAnswerUnavailableWithoutAStatisticsStore() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        let server = AuthenticatedAgentListener(
            listener: .anonymous(), pin: pin, coordinator: try PolicyCoordinator(policy: Policy(rules: [])), writers: .listed([]))
        server.activate()
        defer { server.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: server.listener.endpoint)
        connection.setCodeSigningRequirement(pin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let payloads: [(String, Data)] = [
            ("trafficDestinations", try WireCoding.encoder.encode(TrafficDestinationsQuery())),
            ("eraseHistory", try WireCoding.encoder.encode(EraseHistoryRequest()))
        ]
        for (name, payload) in payloads {
            let answer = LockedBox<String?>(nil)
            let done = expectation(description: name)
            done.assertForOverFulfill = false
            let proxy = try XCTUnwrap(connection.remoteObjectProxyWithErrorHandler { _ in done.fulfill() } as? AgentRPC)
            let reply: @Sendable (Data?, String?) -> Void = { data, error in
                XCTAssertNil(data, name)
                answer.set(error)
                done.fulfill()
            }
            if name == "eraseHistory" {
                proxy.eraseHistory?(payload: payload, withReply: reply)
            } else {
                proxy.trafficDestinations?(payload: payload, withReply: reply)
            }
            await fulfillment(of: [done], timeout: 5)
            XCTAssertEqual(answer.value, "unavailable", name)
        }
    }

    func testAnEraseOfAnUnusableStoreSaysSo() async throws {
        let directory = try makeTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let traffic = directory.appendingPathComponent("traffic")
        try FileManager.default.createDirectory(at: traffic, withIntermediateDirectories: true)
        try Data("not a store".utf8).write(to: traffic.appendingPathComponent("traffic.snapshot"))
        let hub = try TrafficStatsHub(directory: traffic, key: SymmetricKey(data: Data(repeating: 5, count: 32)), durable: false)
        do {
            _ = try await hub.eraseHistory(EraseHistoryRequest())
            XCTFail("an unusable store was erased")
        } catch { XCTAssertEqual(error as? ServiceError, .statisticsUnavailable(rollback: false)) }
        do {
            _ = try await hub.destinations(viewer: 501, includeOtherUsers: false, TrafficDestinationsQuery())
            XCTFail("an unusable store answered")
        } catch { XCTAssertEqual(error as? ServiceError, .statisticsUnavailable(rollback: false)) }
    }
}
