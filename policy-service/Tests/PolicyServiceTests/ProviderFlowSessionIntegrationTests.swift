import Clocks
import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import Synchronization
import Testing
import TrafficStats

@testable import PolicyService

/// The provider's flow session on the live identity resolver (these tests report their own process): reports feed the statistics,
/// closing a connection closes its flows' rows, and the lifecycle of the session and its listener.
@Suite(.tags(.integration))
struct ProviderFlowSessionIntegrationTests {
    let scratch = ScratchFolder("service")
    @Test("a report is listed by the history reply with the decisions detail")
    func aReportIsListedByTheHistoryReplyWithTheDecisionsDetail() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let id = UUID()
        let admittedAt = rig.clock.now()
        try await rig.admit(id, asserted: "asserted.example")
        rig.clock.advance(by: 3)
        try await rig.report(id, sequence: 1, sent: 10, received: 20)
        let snapshot = try await #require(rig.hub).historySnapshot(userID: rig.user)
        let record = try #require(snapshot.connections.first)
        #expect(record.descriptor.flowID == id.uuidString)
        #expect(record.descriptor.historicalVerdict == .allowed)
        #expect(record.descriptor.assertedHostname == "asserted.example", "the detail comes from the decision's flow")
        #expect(record.descriptor.transport == .udp)
        #expect(!record.descriptor.processInstanceID.isEmpty)
        #expect(record.descriptor.startedAt == admittedAt, "the service's own time of the first admission")
        #expect(record.latest == TrafficObservation(sequence: 1, observedAt: admittedAt.addingTimeInterval(3), sent: 10, received: 20))
        #expect(snapshot.totalTraffic == TrafficCounter(sent: 10, received: 20))
        #expect(rig.verifier.status().reportsChecked == 1)
    }

    /// The filter gave up waiting for a prompt and denied the flow: its report opens the row, and the decision that follows finds it.
    @Test("a report of an undecided flow opens its row")
    func aReportOfAnUndecidedFlowOpensItsRow() async throws {
        let rig = try FeedRig.make(scratch: scratch, mode: .interactive)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let id = UUID()
        try await rig.admit(id)
        try await rig.report(id, .deny, sequence: 1, sent: 0, received: 0, closed: true)
        let snapshot = try await #require(rig.hub).historySnapshot(userID: rig.user)
        #expect(snapshot.connections.map(\.descriptor.flowID) == [id.uuidString])
        #expect(snapshot.connections.first?.descriptor.historicalVerdict == .denied)
        #expect(snapshot.connections.first?.descriptor.historicalRuleID == nil)
        #expect(snapshot.connections.first?.latest?.closed == true)
        #expect(snapshot.connectionsOpened == 1)
    }

    /// The OS counts a connection's bytes from its start, also across a new connection between the filter and the service. What the first
    /// one counted is not counted again; what nobody counted yet is.
    @Test("traffic is counted once across a reconnect of the filter")
    func trafficIsCountedOnceAcrossAReconnect() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let hub = try #require(rig.hub)
        let (known, unseen) = (UUID(), UUID())
        try await rig.admit(known)
        try await rig.report(known, sequence: 1, sent: 100, received: 1_000)
        await rig.session.close()
        let next = ProviderFlowSession(admission: rig.coordinator, flowResolver: .ownProcess, traffic: hub)
        rig.clock.advance(by: 5)
        try await rig.admit(known, running: .allowed, over: next)
        try await rig.admit(unseen, running: .undecided, over: next)
        try await rig.report(known, sequence: 1, sent: 120, received: 1_200, over: next)
        try await rig.report(known, sequence: 2, sent: 150, received: 1_500, over: next)
        try await rig.report(unseen, sequence: 1, sent: 7, received: 70, over: next)
        let total = try await hub.historySnapshot(userID: rig.user).totalTraffic
        #expect(total.sent == 100 + 30 + 7)
        #expect(total.received == 1_000 + 300 + 70)
        await next.close()
    }

    @Test("an unusable store does not fail the report")
    func anUnusableStoreDoesNotFailTheReport() async throws {
        let rig = try FeedRig.make(scratch: scratch, damaged: true)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let hub = try #require(rig.hub)
        guard case .unavailable = await hub.integrity else {
            Issue.record("the damaged store is unavailable")
            return
        }
        let id = UUID()
        try await rig.admit(id)
        try await rig.report(id, sequence: 1, sent: 10, received: 20)
        try await rig.report(id, sequence: 2, sent: 15, received: 20, closed: true)
        await hub.drain()
        let dropped = await hub.droppedJobs
        #expect(dropped > 0, "what cannot be recorded is counted, the report stands")
        #expect(rig.verifier.status().reportsChecked == 2)
    }

    @Test("without a hub the verifier still compares")
    func withoutAHubTheVerifierStillCompares() async throws {
        let rig = try FeedRig.make(scratch: scratch, mode: .silentDeny, hub: false)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let id = UUID()
        try await rig.admit(id)
        await #expect(throws: ServiceError.unauthorized, "an allow report without an allow decision is refused") {
            try await rig.report(id, .allow, sequence: 1, sent: 1, received: 1)
        }
        try await rig.report(id, .deny, sequence: 1, sent: 0, received: 0, closed: true)
        let status = rig.verifier.status()
        #expect(status.reportsChecked == 2)
        #expect(status.mismatchCount == 1)
        #expect(status.recent.first?.kind == .allowedWithoutAllowDecision)
    }

    @Test("reports keep their order and an exact repeat changes nothing")
    func reportsKeepTheirOrderAndAnExactRepeatChangesNothing() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let hub = try #require(rig.hub)
        let id = UUID()
        try await rig.admit(id)
        try await rig.report(id, sequence: 2, sent: 10, received: 20)
        await hub.drain()
        let generation = await hub.status().generation
        try await rig.report(id, sequence: 2, sent: 10, received: 20)
        await hub.drain()
        let repeated = await hub.status().generation
        #expect(repeated == generation, "an exact repeat records nothing")
        func refusal(_ disposition: Action = .allow, sequence: UInt64, sent: UInt64, received: UInt64, closed: Bool = false) async -> ServiceError? {
            do {
                try await rig.report(id, disposition, sequence: sequence, sent: sent, received: received, closed: closed)
                return nil
            } catch { return error as? ServiceError }
        }
        let conflicting = await refusal(sequence: 2, sent: 11, received: 20)
        #expect(conflicting == .flowIdentityConflict, "the same sequence with other counters")
        let older = await refusal(sequence: 1, sent: 10, received: 20)
        #expect(older == .unauthorized, "an older sequence")
        let backwards = await refusal(sequence: 3, sent: 9, received: 20)
        #expect(backwards == .unauthorized, "counters that went back")
        let otherVerdict = await refusal(.deny, sequence: 3, sent: 10, received: 20)
        #expect(otherVerdict == .flowIdentityConflict, "a report must keep the first one's verdict")
        try await rig.report(id, sequence: 3, sent: 12, received: 25, closed: true)
        let afterClose = await refusal(sequence: 4, sent: 12, received: 25)
        #expect(afterClose == .unauthorized, "a closed flow reports nothing more")
        let rows = try await rig.rows()
        let row = try #require(rows.first)
        #expect(row.bytesOut == 12)
        #expect(row.bytesIn == 25)
        #expect(row.report?.sequence == 3)
    }

    @Test("closing the connection closes the rows of its flows")
    func closingTheConnectionClosesTheRowsOfItsFlows() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let (reportedClosed, reportedOpen, neverReported) = (UUID(), UUID(), UUID())
        for id in [reportedClosed, reportedOpen, neverReported] { try await rig.admit(id) }
        try await rig.report(reportedClosed, sequence: 1, sent: 1, received: 1, closed: true)
        rig.clock.advance(by: 5)
        try await rig.report(reportedOpen, sequence: 1, sent: 2, received: 2)
        rig.clock.advance(by: 5)
        await rig.session.close()
        let rows = Dictionary(uniqueKeysWithValues: try await rig.rows().map { ($0.connectionID, $0) })
        let start = Int64(1_800_000_000)
        #expect(rows[reportedClosed.uuidString]?.closedAt == start, "closed by its report")
        #expect(rows[reportedOpen.uuidString]?.closedAt == (start + 10), "closed when the connection ended")
        #expect(rows[neverReported.uuidString]?.closedAt == (start + 10))
        let overview = try await #require(rig.hub).overview(userID: rig.user)
        #expect(overview.activeConnections == 0)
    }

    @Test("a retired flows row is closed")
    func aRetiredFlowsRowIsClosed() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let id = UUID()
        try await rig.admit(id)
        try await rig.report(id, sequence: 1, sent: 1, received: 1)
        rig.clock.advance(by: 2)
        let retired = await rig.session.retire(id.uuidString)
        #expect(retired)
        let rows = try await rig.rows()
        #expect(rows.first?.closedAt == 1_800_000_002)
    }

    @Test("a quiet reported flow keeps its row and an idle one retires after three days")
    func aQuietReportedFlowKeepsItsRowAndAnIdleOneRetiresAfterThreeDays() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let (quiet, idle) = (UUID(), UUID())
        try await rig.admit(quiet)
        try await rig.admit(idle)
        try await rig.report(quiet, sequence: 1, sent: 5, received: 5)
        try await rig.report(idle, sequence: 1, sent: 5, received: 5)
        // A report with no new bytes refreshes the row once an hour, not more often.
        rig.clock.advance(by: 1_800)
        try await rig.report(quiet, sequence: 2, sent: 5, received: 5)
        var rows = try await rig.rows()
        #expect(rows.first { $0.connectionID == quiet.uuidString }?.lastSeen == 1_800_000_000, "half an hour: no refresh")
        rig.clock.advance(by: 1_800)
        try await rig.report(quiet, sequence: 3, sent: 5, received: 5)
        rows = try await rig.rows()
        #expect(rows.first { $0.connectionID == quiet.uuidString }?.lastSeen == 1_800_003_600, "an hour: refreshed")
        // Three days and more of hourly quiet reports: the quiet row stays, the idle one goes.
        for sequence in UInt64(4)...80 {
            rig.clock.advance(by: 3_600)
            try await rig.report(quiet, sequence: sequence, sent: 5, received: 5)
        }
        let ids = Set(try await rig.rows().map(\.connectionID))
        #expect(ids.contains(quiet.uuidString))
        #expect(!(ids.contains(idle.uuidString)), "an idle open row retires 3 days after its last traffic")
    }

    /// Reports were refused for as long as the clock had been set back: their bytes were lost and closed connections stayed open.
    @Test("a clock that is set back loses no report")
    func aClockThatIsSetBackLosesNoReport() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let id = UUID()
        try await rig.admit(id)
        try await rig.report(id, sequence: 1, sent: 1, received: 1)
        #expect(try await rig.rows().count == 1, "written before the clock changes, as at the service's next tick")
        rig.clock.advance(by: -3_600)
        try await rig.report(id, sequence: 2, sent: 5, received: 5, closed: true)
        await #expect(throws: ServiceError.unauthorized, "a closed flow reports nothing more") {
            try await rig.report(id, sequence: 3, sent: 6, received: 6)
        }
        let row = try #require(try await rig.rows().first)
        #expect(row.bytesOut == 5 && row.closedAt != nil)
    }

    @Test("provider close drains reports and is idempotent")
    func providerCloseDrainsReportsAndIsIdempotent() async throws {
        let directory = try scratch.privateDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = try TrafficStatsHub(directory: directory, key: SymmetricKey(data: Data(repeating: 4, count: 32)), durable: false)
        let coordinator = try PolicyCoordinator(policy: Policy(rules: [], mode: .silentAllow), observer: hub)
        let session = ProviderFlowSession(admission: coordinator, flowResolver: .ownProcess, traffic: hub)
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let owner = try AuditProcessIdentity.inspectToken(token)
        let id = UUID()
        let timestamp = Date().addingTimeInterval(-2)
        let envelope = ProviderFlowEnvelope(
            id: id, sourceAppAuditToken: token, direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.10", remotePort: 443, observedAt: timestamp)
        _ = try await session.evaluate(envelope)
        let tasks = (1...64).map { sequence in
            Task {
                let report = ProviderReport(
                    flowID: id, disposition: .allow,
                    observation: TrafficObservation(
                        sequence: UInt64(sequence), observedAt: timestamp.addingTimeInterval(1), sent: UInt64(sequence), received: 0))
                try? await session.report(report)
            }
        }
        async let first: Void = session.close()
        async let second: Void = session.close()
        _ = await (first, second)
        let atClose = try await hub.historySnapshot(userID: owner.effectiveUserID)
        for task in tasks { await task.value }
        let afterTasks = try await hub.historySnapshot(userID: owner.effectiveUserID)
        #expect(atClose == afterTasks)
        await #expect(throws: ServiceError.stopped, "Closed provider admitted work") {
            _ = try await session.evaluate(envelope)
        }
    }

    /// The flow session and the DNS handler of one provider connection share its operation gate: closing the connection waits for a
    /// DNS call in flight, and a DNS call after the close is refused with `stopped`, as it was when both lived in one session.
    @Test("provider close waits for DNS calls and refuses them afterwards")
    func providerCloseWaitsForDNSCallsAndRefusesThemAfterwards() async throws {
        let coordinator = try PolicyCoordinator(policy: Policy(rules: [], mode: .silentAllow))
        let gate = ListenerOperationGate()
        let session = ProviderFlowSession(admission: coordinator, flowResolver: .ownProcess, gate: gate)
        let release = AsyncStream<Void>.makeStream()
        let entered = AsyncStream<Void>.makeStream()
        let services = ProviderDNSHandler.Services(
            policy: coordinator, attribution: nil, telemetry: nil, traffic: nil, bootID: nil,
            processResolver: AuditDNSProcessResolver(identity: ProcessIdentityResolver.live, clock: SystemClock()),
            queryIdentity: TrustedDNSQueryIdentityResolver(resolver: .ownProcess, clock: SystemClock()),
            proxySettings: {
                entered.continuation.yield()
                for await _ in release.stream { break }
                return Data("{}".utf8)
            }, dnsBlockingEnabled: nil)
        let dns = ProviderDNSHandler(services: services, gate: gate, owner: UUID())
        let inFlight = Task { try await dns.dnsProxySettings() }
        for await _ in entered.stream { break }
        let closed = Mutex(false)
        let closing = Task {
            await session.close()
            closed.withLock { $0 = true }
        }
        // Let the close task reach the gate while the DNS call is held.
        for _ in 0..<100 { await Task.yield() }
        #expect(gate.isClosed)
        #expect(!(closed.withLock { $0 }), "close returned while a DNS call was in flight")
        release.continuation.yield()
        let settings = try await inFlight.value
        #expect(settings == Data("{}".utf8))
        await closing.value
        await #expect(throws: ServiceError.stopped, "A closed connection answered a DNS call") {
            _ = try await dns.dnsProxySettings()
        }
    }

    @Test("listener stop rejects later direct admission without activation")
    func listenerStopRejectsLaterDirectAdmissionWithoutActivation() async throws {
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []))
        let pin = try PeerCodePin.developer(team: "A1B2C3D4E5", bundleIdentifier: "local.openconnection.provider")
        let provider = AuthenticatedProviderListener(listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, flowResolver: .ownProcess)
        let agent = AuthenticatedAgentListener(listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, writers: .listed([]))
        await provider.stop()
        await agent.stop()
        provider.activate()
        agent.activate()  // stopped listeners cannot be reactivated
        let unused = NSXPCConnection(listenerEndpoint: NSXPCListener.anonymous().endpoint)
        #expect(!(provider.listener(provider.listener, shouldAcceptNewConnection: unused)))
        #expect(!(agent.listener(agent.listener, shouldAcceptNewConnection: unused)))
        unused.invalidate()
    }
}
