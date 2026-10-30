import Clocks
import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import TrafficStats
import XCTest

@testable import PolicyService

/// One provider session over a coordinator and the statistics hub on a manual clock, admitting flows of this process.
struct FeedRig {
    let directory: URL
    let clock: ManualClock
    let coordinator: PolicyCoordinator
    let hub: TrafficStatsHub?
    let verifier: FilterVerifier
    let session: ProviderFlowSession
    let user: UInt32

    static func make(mode: OperationMode = .silentAllow, hub withHub: Bool = true, damaged: Bool = false) throws -> FeedRig {
        let directory = try makeTestDirectory()
        let clock = ManualClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let traffic = directory.appendingPathComponent("traffic")
        if damaged {
            try FileManager.default.createDirectory(at: traffic, withIntermediateDirectories: true)
            try Data("not a store".utf8).write(to: traffic.appendingPathComponent("traffic.snapshot"))
        }
        let hub = withHub ? try TrafficStatsHub(directory: traffic, key: SymmetricKey(data: Data(repeating: 3, count: 32)), durable: false, clock: clock) : nil
        let coordinator = try PolicyCoordinator(policy: Policy(rules: [], mode: mode), clock: clock, observer: hub)
        let verifier = FilterVerifier()
        verifier.setEnabled(true)
        let session = ProviderFlowSession(admission: coordinator, flowResolver: .ownProcess, traffic: hub, verifier: verifier)
        let user = try AuditProcessIdentity.inspectToken(AuditProcessIdentity.currentProcessAuditToken()).effectiveUserID
        return FeedRig(directory: directory, clock: clock, coordinator: coordinator, hub: hub, verifier: verifier, session: session, user: user)
    }

    func admit(_ id: UUID, asserted: String? = nil) async throws {
        let envelope = ProviderFlowEnvelope(
            id: id, sourceAppAuditToken: try AuditProcessIdentity.currentProcessAuditToken(), direction: .outgoing, transport: .udp,
            remoteAddress: "203.0.113.10", remotePort: 443, assertedHostname: asserted, observedAt: clock.now())
        _ = try await session.evaluate(envelope)
    }

    func report(_ id: UUID, _ disposition: Action = .allow, sequence: UInt64, sent: UInt64, received: UInt64, closed: Bool = false) async throws {
        let observation = TrafficObservation(sequence: sequence, observedAt: clock.now(), sent: sent, received: received, closed: closed)
        try await session.report(ProviderReport(flowID: id, disposition: disposition, observation: observation))
    }

    func rows() async throws -> [ConnectionSummary] {
        try await XCTUnwrap(hub).history(userID: user)?.connections(limit: 100, scope: .user(user)) ?? []
    }
}

/// K31: a report needs no history store. The session checks the flow, then the filter verification, then the report's order, and
/// records through the hub, which cannot fail a report (history-store-design.md, plan step 6).
final class ReportFeedsStatisticsWithoutHistoryTests: XCTestCase {
    func testAReportIsListedByTheHistoryReplyWithTheDecisionsDetail() async throws {
        let rig = try FeedRig.make()
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let id = UUID()
        let admittedAt = rig.clock.now()
        try await rig.admit(id, asserted: "asserted.example")
        rig.clock.advance(by: 3)
        try await rig.report(id, sequence: 1, sent: 10, received: 20)
        let snapshot = try await XCTUnwrap(rig.hub).historySnapshot(userID: rig.user)
        let record = try XCTUnwrap(snapshot.connections.first)
        XCTAssertEqual(record.descriptor.flowID, id.uuidString)
        XCTAssertEqual(record.descriptor.historicalVerdict, .allowed)
        XCTAssertEqual(record.descriptor.assertedHostname, "asserted.example", "the detail comes from the decision's flow")
        XCTAssertEqual(record.descriptor.transport, .udp)
        XCTAssertFalse(record.descriptor.processInstanceID.isEmpty)
        XCTAssertEqual(record.descriptor.startedAt, admittedAt, "the service's own time of the first admission")
        XCTAssertEqual(record.latest, TrafficObservation(sequence: 1, observedAt: admittedAt.addingTimeInterval(3), sent: 10, received: 20))
        XCTAssertEqual(snapshot.totalTraffic, TrafficCounter(sent: 10, received: 20))
        XCTAssertEqual(rig.verifier.status().reportsChecked, 1)
    }

    /// The filter gave up waiting for a prompt and denied the flow: its report opens the row, and the decision that follows finds it.
    func testAReportOfAnUndecidedFlowOpensItsRow() async throws {
        let rig = try FeedRig.make(mode: .interactive)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let id = UUID()
        try await rig.admit(id)
        try await rig.report(id, .deny, sequence: 1, sent: 0, received: 0, closed: true)
        let snapshot = try await XCTUnwrap(rig.hub).historySnapshot(userID: rig.user)
        XCTAssertEqual(snapshot.connections.map(\.descriptor.flowID), [id.uuidString])
        XCTAssertEqual(snapshot.connections.first?.descriptor.historicalVerdict, .denied)
        XCTAssertNil(snapshot.connections.first?.descriptor.historicalRuleID)
        XCTAssertEqual(snapshot.connections.first?.latest?.closed, true)
        XCTAssertEqual(snapshot.connectionsOpened, 1)
    }

    func testAnUnusableStoreDoesNotFailTheReport() async throws {
        let rig = try FeedRig.make(damaged: true)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let hub = try XCTUnwrap(rig.hub)
        guard case .unavailable = await hub.integrity else { return XCTFail("the damaged store is unavailable") }
        let id = UUID()
        try await rig.admit(id)
        try await rig.report(id, sequence: 1, sent: 10, received: 20)
        try await rig.report(id, sequence: 2, sent: 15, received: 20, closed: true)
        await hub.drain()
        let dropped = await hub.droppedJobs
        XCTAssertGreaterThan(dropped, 0, "what cannot be recorded is counted, the report stands")
        XCTAssertEqual(rig.verifier.status().reportsChecked, 2)
    }

    func testWithoutAHubTheVerifierStillCompares() async throws {
        let rig = try FeedRig.make(mode: .silentDeny, hub: false)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let id = UUID()
        try await rig.admit(id)
        do {
            try await rig.report(id, .allow, sequence: 1, sent: 1, received: 1)
            XCTFail("an allow report without an allow decision is refused")
        } catch { XCTAssertEqual(error as? ServiceError, .unauthorized) }
        try await rig.report(id, .deny, sequence: 1, sent: 0, received: 0, closed: true)
        let status = rig.verifier.status()
        XCTAssertEqual(status.reportsChecked, 2)
        XCTAssertEqual(status.mismatchCount, 1)
        XCTAssertEqual(status.recent.first?.kind, .allowedWithoutAllowDecision)
    }

    func testReportsKeepTheirOrderAndAnExactRepeatChangesNothing() async throws {
        let rig = try FeedRig.make()
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let hub = try XCTUnwrap(rig.hub)
        let id = UUID()
        try await rig.admit(id)
        try await rig.report(id, sequence: 2, sent: 10, received: 20)
        await hub.drain()
        let generation = await hub.status().generation
        try await rig.report(id, sequence: 2, sent: 10, received: 20)
        await hub.drain()
        let repeated = await hub.status().generation
        XCTAssertEqual(repeated, generation, "an exact repeat records nothing")
        func refusal(_ disposition: Action = .allow, sequence: UInt64, sent: UInt64, received: UInt64, closed: Bool = false) async -> ServiceError? {
            do {
                try await rig.report(id, disposition, sequence: sequence, sent: sent, received: received, closed: closed)
                return nil
            } catch { return error as? ServiceError }
        }
        let conflicting = await refusal(sequence: 2, sent: 11, received: 20)
        XCTAssertEqual(conflicting, .flowIdentityConflict, "the same sequence with other counters")
        let older = await refusal(sequence: 1, sent: 10, received: 20)
        XCTAssertEqual(older, .unauthorized, "an older sequence")
        let backwards = await refusal(sequence: 3, sent: 9, received: 20)
        XCTAssertEqual(backwards, .unauthorized, "counters that went back")
        let otherVerdict = await refusal(.deny, sequence: 3, sent: 10, received: 20)
        XCTAssertEqual(otherVerdict, .flowIdentityConflict, "a report must keep the first one's verdict")
        try await rig.report(id, sequence: 3, sent: 12, received: 25, closed: true)
        let afterClose = await refusal(sequence: 4, sent: 12, received: 25)
        XCTAssertEqual(afterClose, .unauthorized, "a closed flow reports nothing more")
        let rows = try await rig.rows()
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.bytesOut, 12)
        XCTAssertEqual(row.bytesIn, 25)
        XCTAssertEqual(row.report?.sequence, 3)
    }
}

/// BUG-MON-03: a provider connection that ends closes the rows of the flows it admitted, a retired flow's row is closed, and an idle
/// open row retires 3 days after its last traffic, while a quiet flow that the filter still reports keeps its row.
final class ProviderCloseClosesItsFlowsTests: XCTestCase {
    func testClosingTheConnectionClosesTheRowsOfItsFlows() async throws {
        let rig = try FeedRig.make()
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
        XCTAssertEqual(rows[reportedClosed.uuidString]?.closedAt, start, "closed by its report")
        XCTAssertEqual(rows[reportedOpen.uuidString]?.closedAt, start + 10, "closed when the connection ended")
        XCTAssertEqual(rows[neverReported.uuidString]?.closedAt, start + 10)
        let overview = try await XCTUnwrap(rig.hub).overview(userID: rig.user)
        XCTAssertEqual(overview.activeConnections, 0)
    }

    func testARetiredFlowsRowIsClosed() async throws {
        let rig = try FeedRig.make()
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let id = UUID()
        try await rig.admit(id)
        try await rig.report(id, sequence: 1, sent: 1, received: 1)
        rig.clock.advance(by: 2)
        let retired = await rig.session.retire(id.uuidString)
        XCTAssertTrue(retired)
        let rows = try await rig.rows()
        XCTAssertEqual(rows.first?.closedAt, 1_800_000_002)
    }

    func testAQuietReportedFlowKeepsItsRowAndAnIdleOneRetiresAfterThreeDays() async throws {
        let rig = try FeedRig.make()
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
        XCTAssertEqual(rows.first { $0.connectionID == quiet.uuidString }?.lastSeen, 1_800_000_000, "half an hour: no refresh")
        rig.clock.advance(by: 1_800)
        try await rig.report(quiet, sequence: 3, sent: 5, received: 5)
        rows = try await rig.rows()
        XCTAssertEqual(rows.first { $0.connectionID == quiet.uuidString }?.lastSeen, 1_800_003_600, "an hour: refreshed")
        // Three days and more of hourly quiet reports: the quiet row stays, the idle one goes.
        for sequence in UInt64(4)...80 {
            rig.clock.advance(by: 3_600)
            try await rig.report(quiet, sequence: sequence, sent: 5, received: 5)
        }
        let ids = Set(try await rig.rows().map(\.connectionID))
        XCTAssertTrue(ids.contains(quiet.uuidString))
        XCTAssertFalse(ids.contains(idle.uuidString), "an idle open row retires 3 days after its last traffic")
    }
}
