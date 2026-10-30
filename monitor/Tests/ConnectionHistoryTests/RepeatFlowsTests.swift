import XCTest
import PolicyWire

@testable import ConnectionHistory

/// Owner report from the VM (see `RepeatConnectionsTests` in TrafficStatsTests): new flows of one process must keep being listed.
/// The history store keys flows by user and flow ID only; the process and the address take no part in it.
final class RepeatFlowsTests: XCTestCase {
    func testEveryFlowOfOneProcessToANewAddressIsListedAndRecorded() async throws {
        let store = try ConnectionHistoryStore()
        let origin = Date(timeIntervalSince1970: 1_800_000_000)
        for i in 0..<200 {
            let now = origin.addingTimeInterval(Double(i))
            let descriptor = ConnectionDescriptor(
                flowID: "flow-\(i)", userID: 501, processInstanceID: "process-instance-1", executablePath: "/Library/Parallels Guest Tools/prltoolsd",
                remoteAddress: "10.211.\(i / 250).\(i % 250)", remotePort: 443, startedAt: now, historicalVerdict: .allowed)
            try await store.open(descriptor, now: now)
            try await store.observe(
                flowID: "flow-\(i)", userID: 501, TrafficObservation(sequence: 1, observedAt: now, sent: 10, received: 20), now: now)
        }
        let snapshot = try await store.snapshot(viewerUID: 501, now: origin.addingTimeInterval(200))
        XCTAssertEqual(snapshot.connections.count, 200)
        XCTAssertEqual(snapshot.connectionsOpened, 200)
        XCTAssertEqual(Set(snapshot.connections.map(\.descriptor.remoteAddress)).count, 200)
    }

    /// The service stamps a report with the time it took at its start and hands it over after awaiting other work, so a report that
    /// began earlier can arrive after one that began later. That must not make the earlier flow vanish (BUG-MON-04's clamp).
    func testAReportThatStartedEarlierButArrivesLaterIsStillRecorded() async throws {
        let store = try ConnectionHistoryStore()
        let origin = Date(timeIntervalSince1970: 1_800_000_000)
        func descriptor(_ id: String, _ at: Double) -> ConnectionDescriptor {
            ConnectionDescriptor(
                flowID: id, userID: 501, processInstanceID: "process-instance-1", executablePath: "/Library/Parallels Guest Tools/prltoolsd",
                remoteAddress: "10.211.55.\(id.count)", remotePort: 443, startedAt: origin.addingTimeInterval(at), historicalVerdict: .allowed)
        }
        // Report B (started at +2) is handed over first, then report A (started at +1).
        try await store.open(descriptor("flow-b", 2), now: origin.addingTimeInterval(2))
        try await store.open(descriptor("flow-aa", 1), now: origin.addingTimeInterval(1))
        try await store.observe(
            flowID: "flow-aa", userID: 501, TrafficObservation(sequence: 1, observedAt: origin.addingTimeInterval(1), sent: 1, received: 1, closed: true),
            now: origin.addingTimeInterval(1))
        let snapshot = try await store.snapshot(viewerUID: 501, now: origin.addingTimeInterval(3))
        XCTAssertEqual(snapshot.connections.count, 2)
    }
}
