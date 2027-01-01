import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import SharedTestSupport
import Testing
import TrafficStats

@testable import PolicyService

/// The destination list and the history erase, authorized like the connection list (history-store-design.md, section 5).
extension AgentEndpointIntegrationTests {
    func decision(_ id: String, host: String, user: UInt32? = nil, rule: String? = nil, address: String = "198.51.100.7") -> DecisionEvent {
        var flow = Flow(
            id: id, process: ProcessIdentity(path: "/usr/bin/curl"), userID: user ?? me, direction: .outgoing, transport: .tcp, remoteAddress: address,
            remotePort: 443, verifiedHostnames: [host], timestamp: Date())
        flow.loginSessionID = "s"
        return DecisionEvent(
            flow: flow, decision: ServiceDecision(flowID: id, action: .allow, ruleID: rule, reason: "t", hideFromMonitor: false), source: .policy, at: Date())
    }

    /// Two programs' worth of history: two pairs of this user, one of another user, rule usage of two rules, a hidden-free total.
    func seed(_ h: ServiceHarness) async {
        h.hub.decisionMade(decision("c1", host: "a.example", rule: "r1"))
        h.hub.recordTraffic(userID: me, flowID: "c1", bytesIn: 300, bytesOut: 30, closed: true)
        h.hub.decisionMade(decision("c2", host: "b.example", rule: "r2"))
        h.hub.decisionMade(decision("x1", host: "a.example", user: me &+ 1))
        h.hub.recordTraffic(userID: me &+ 1, flowID: "x1", bytesIn: 99_999, bytesOut: 0, closed: false)
        await h.hub.drain()
    }

    func destinations(_ h: ServiceHarness, _ agent: NSXPCConnection, _ change: (inout TrafficDestinationsQuery) -> Void = { _ in }) async throws
        -> [TrafficDestinationRow]
    {
        var query = TrafficDestinationsQuery()
        change(&query)
        let payload = try WireCoding.encoder.encode(query)
        return try await h.agentDecode([TrafficDestinationRow].self, agent) { $0.trafficDestinations?(payload: payload, withReply: $1) }
    }

    func erase(_ h: ServiceHarness, _ agent: NSXPCConnection, includeRuleUsage: Bool? = nil) async throws -> EraseHistoryResult {
        let payload = try WireCoding.encoder.encode(EraseHistoryRequest(includeRuleUsage: includeRuleUsage))
        return try await h.agentDecode(EraseHistoryResult.self, agent) { $0.eraseHistory?(payload: payload, withReply: $1) }
    }

    @Test("a user who is not a writer lists their own pairs only")
    func aUserWhoIsNotAWriterListsTheirOwnPairsOnly() async throws {
        let h = try await ServiceHarness.make(writers: [me &+ 1])
        defer { Task { await h.shutdown() } }
        await seed(h)
        let agent = h.connectAgent()
        let rows = try await destinations(h, agent)
        #expect(Set(rows.map(\.host)) == ["a.example", "b.example"])
        #expect(rows.allSatisfy { $0.userID == me })
        #expect(rows.first { $0.host == "a.example" }?.bytesIn == 300, "the other user's 99999 bytes are not in it")
        let asked = try await destinations(h, agent) { $0.includeOtherUsers = true }
        #expect(asked.count == 2, "a user who is not a writer is never shown others")
        let program = try await destinations(h, agent) {
            $0.process = "/usr/bin/curl"
            $0.hostContains = "b."
            $0.outcome = .allowed
            $0.windowSeconds = 3_600
        }
        #expect(program.map(\.host) == ["b.example"])
        await h.shutdown()
    }

    @Test("a writer sees other users pairs only while the setting allows")
    func aWriterSeesOtherUsersPairsOnlyWhileTheSettingAllows() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        await seed(h)
        let agent = h.connectAgent()
        let hidden = try await destinations(h, agent) { $0.includeOtherUsers = true }
        #expect(hidden.count == 2, "\"Hide my connections from other users\" is on by default")
        let current = await h.configuration.settings()
        _ = try await h.configuration.updateSettings(
            SettingsChange(
                expectedRevision: current.revision,
                data: Data(#"{"schema":1,"settings":{"security":{"hideConnectionsFromOtherUsers":false},"monitor":{},"profiles":{}}}"#.utf8)))
        let all = try await destinations(h, agent) { $0.includeOtherUsers = true }
        #expect(all.count == 3)
        #expect(all.first { $0.userID == me &+ 1 }?.bytesIn == 99_999)
        await h.shutdown()
    }

    @Test("bad and malformed destination queries answer invalid")
    func badAndMalformedDestinationQueriesAnswerInvalid() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        await #expect(throws: ServiceReplyError.invalid("Invalid destination query"), "limit 0 accepted") {
            _ = try await destinations(h, agent) { $0.limit = 0 }
        }
        await #expect(throws: ServiceReplyError.invalid("Malformed request"), "a malformed request accepted") {
            _ = try await h.agentCall(agent) { $0.trafficDestinations?(payload: Data("[]".utf8), withReply: $1) }
        }
        await h.shutdown()
    }

    @Test("only a writer may erase and the origin gate applies")
    func onlyAWriterMayEraseAndTheOriginGateApplies() async throws {
        let user = try await ServiceHarness.make(writers: [me &+ 1])
        defer { Task { await user.shutdown() } }
        await seed(user)
        await #expect(throws: ServiceReplyError.unauthorized, "a user who is not a writer erased the history") {
            _ = try await erase(user, user.connectAgent())
        }
        let kept = try await user.hub.connections(userID: me, TrafficConnectionsQuery())
        #expect(kept.count == 2, "nothing was erased")
        await user.shutdown()

        let terminal = try await ServiceHarness.make(origin: .terminal)
        defer { Task { await terminal.shutdown() } }
        await seed(terminal)
        await #expect(throws: ServiceReplyError.unauthorized, "a writer's call from a terminal needs a permission") {
            _ = try await erase(terminal, terminal.connectAgent())
        }
        let still = try await terminal.hub.connections(userID: me, TrafficConnectionsQuery())
        #expect(still.count == 2)
        await terminal.shutdown()
    }

    @Test("a writer erases everyones history and the rule usage stays")
    func aWriterErasesEveryonesHistoryAndTheRuleUsageStays() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        await seed(h)
        let agent = h.connectAgent()
        let before = await h.hub.status().generation ?? 0
        let result = try await erase(h, agent)
        #expect(result.connections == 3, "two of this user and one of another")
        #expect(result.destinations == 3)
        #expect(result.ruleUsage == 0)
        #expect(result.generation > before)
        let status = await h.hub.status()
        #expect(status.generation == result.generation, "committed before the reply")
        let rows = try await h.agentDecode([TrafficConnectionRow].self, agent) {
            $0.trafficConnections(payload: (try? WireCoding.encoder.encode(TrafficConnectionsQuery())) ?? Data(), withReply: $1)
        }
        #expect(rows.isEmpty)
        let listed = try await destinations(h, agent)
        #expect(listed.isEmpty)
        let overview = try await h.agentDecode(TrafficOverview.self, agent) { $0.trafficOverview(withReply: $1) }
        #expect(overview.all.bytesIn == 0)
        let top = try await h.hub.top(userID: me, TrafficTopQuery(dimension: .process, windowSeconds: nil))
        #expect(top.isEmpty)
        let usage = try await h.agentDecode([RuleUsageEntry].self, agent) { $0.ruleUsage(withReply: $1) }
        #expect(usage.map(\.ruleID).sorted() == ["r1", "r2"], "rule usage is kept unless the request asks for it")
        let history = try await h.agentDecode(UserHistorySnapshot.self, agent) { $0.history(withReply: $1) }
        #expect(history.connections.isEmpty)
        // Recording goes on.
        h.hub.decisionMade(decision("c9", host: "new.example"))
        await h.hub.drain()
        let after = try await destinations(h, agent)
        #expect(after.map(\.host) == ["new.example"])
        await h.shutdown()
    }

    @Test("the request can erase the rule usage too")
    func theRequestCanEraseTheRuleUsageToo() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        await seed(h)
        let agent = h.connectAgent()
        let result = try await erase(h, agent, includeRuleUsage: true)
        #expect(result.ruleUsage == 2)
        let usage = try await h.agentDecode([RuleUsageEntry].self, agent) { $0.ruleUsage(withReply: $1) }
        #expect(usage.isEmpty)
        await h.shutdown()
    }

    @Test("after the erase and a restart nothing is left except what was kept")
    func afterTheEraseAndARestartNothingIsLeftExceptWhatWasKept() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        await seed(h)
        _ = try await erase(h, h.connectAgent())
        let copy = try scratch.privateDirectory()
        defer { try? FileManager.default.removeItem(at: copy) }
        let source = h.directory.appendingPathComponent("traffic")
        for name in try FileManager.default.contentsOfDirectory(atPath: source.path) {
            try FileManager.default.copyItem(at: source.appendingPathComponent(name), to: copy.appendingPathComponent(name))
        }
        let reopened = try PersistentTrafficHistory(
            directory: copy, key: SymmetricKey(data: Data(repeating: 5, count: 32)), configuration: .allTime, durable: false, clock: { 1_900_000_000 })
        let state = await reopened.history
        #expect(state.connectionCount == 0)
        #expect(state.destinationCount == 0)
        #expect(state.counters(.all) == Counters())
        #expect(state.top(.process, windowSeconds: nil).isEmpty)
        #expect(state.allRuleUsage().keys.sorted() == ["r1", "r2"])
        #expect(state.top(.host, windowSeconds: nil).isEmpty, "no server name is left")
        #expect(state.top(.rule, windowSeconds: 1_000_000_000).isEmpty)
        await h.shutdown()
    }

    @Test("the erase also clears the memory only view while recording is off")
    func theEraseAlsoClearsTheMemoryOnlyViewWhileRecordingIsOff() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        h.hub.setRecording(false)
        h.hub.decisionMade(decision("m1", host: "mem.example"))
        await h.hub.drain()
        let live = try await h.hub.connections(userID: me, TrafficConnectionsQuery())
        #expect(live.count == 1, "the live view holds it")
        _ = try await erase(h, h.connectAgent())
        let gone = try await h.hub.connections(userID: me, TrafficConnectionsQuery())
        #expect(gone.isEmpty)
        let recording = await h.hub.isRecording()
        #expect(!recording, "the switch stays as it was")
        await h.shutdown()
    }

    @Test("a blocked lookup is hidden with the connections around it")
    func aBlockedLookupIsHiddenWithTheConnectionsAroundIt() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        h.hub.decisionMade(decision("3F2504E0-4F89-41D3-9A0C-0305E82C3301", host: "a.example"))
        for name in ["ads.example", "more-ads.example"] {
            h.hub.recordBlockedLookup(BlockedLookup(name: name, ruleID: "list-1", processPath: "/usr/bin/curl", userID: me))
        }
        await h.hub.drain()
        let rows = try await h.hub.connections(userID: me, TrafficConnectionsQuery())
        #expect(rows.count == 3)
        let agent = h.connectAgent()
        let one = try #require(rows.first { $0.host == "more-ads.example" }?.connectionID)
        let hidden = await agentReply(agent) { proxy, reply in proxy.hide(flowID: one) { reply(nil, $0 ? "hidden" : "refused") } }
        #expect(hidden?.error == "hidden", "the call for one row")
        let payload = try WireCoding.encoder.encode(HideRequest(flowIDs: rows.map(\.connectionID)))
        let result = try await h.agentDecode(HideResult.self, agent) { $0.hideConnections(payload: payload, withReply: $1) }
        #expect(result.hiddenInTraffic == 2)
        #expect(try await h.hub.connections(userID: me, TrafficConnectionsQuery()).isEmpty)
        await h.shutdown()
    }

    @Test("both calls answer unavailable without a statistics store")
    func bothCallsAnswerUnavailableWithoutAStatisticsStore() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(#require(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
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
            let reply = await agentReply(connection) { proxy, reply in
                if name == "eraseHistory" {
                    proxy.eraseHistory?(payload: payload, withReply: reply)
                } else {
                    proxy.trafficDestinations?(payload: payload, withReply: reply)
                }
            }
            #expect(reply?.data == nil, "\(name)")
            #expect(reply?.error == "unavailable", "\(name)")
        }
    }
}
