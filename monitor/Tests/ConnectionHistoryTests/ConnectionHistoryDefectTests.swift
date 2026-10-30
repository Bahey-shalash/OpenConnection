import XCTest
import CryptoKit
import PolicyWire

@testable import ConnectionHistory

/// BUG-MON-03 and BUG-MON-04: flows that never report closed, and the persisted watermark after a backwards clock step.
final class ConnectionHistoryDefectTests: XCTestCase, @unchecked Sendable {
    private let origin = Date(timeIntervalSince1970: 1_800_000_000)
    private func date(_ seconds: Double) -> Date { origin.addingTimeInterval(seconds) }
    private func descriptor(_ id: String, started: Double) -> ConnectionDescriptor {
        ConnectionDescriptor(
            flowID: id, userID: 501, processInstanceID: "process-instance-1", executablePath: "/Applications/Example.app/Contents/MacOS/Example",
            remoteAddress: "203.0.113.3", startedAt: date(started), historicalVerdict: .allowed)
    }

    /// Pins invariants.md K31. The correct rule: flows idle past the retention are retired and new flows are accepted.
    func testFlowsThatNeverCloseAreRetiredAfterTheRetention() async throws {
        let store = try ConnectionHistoryStore(limits: HistoryLimits(maximumVisibleFlows: 3, closedDetailRetentionSeconds: 100))
        for index in 0..<3 { try await store.open(descriptor("flow-\(index)", started: Double(index)), now: date(Double(index))) }
        var error: Error?
        do { try await store.open(descriptor("flow-new", started: 1000), now: date(1000)) } catch let thrown { error = thrown }
        XCTAssertNil(error)
    }

    /// Pins invariants.md K32 and D42. The correct rule: a clock stepped backwards does not stop recording.
    func testBackwardsClockStepDoesNotStopRecording() async throws {
        let store = try ConnectionHistoryStore()
        try await store.open(descriptor("flow-a", started: 86_400), now: date(86_400))
        var error: Error?
        do { try await store.open(descriptor("flow-b", started: 86_390), now: date(86_390)) } catch let thrown { error = thrown }
        XCTAssertNil(error)
        let skew = await store.clockSkew
        XCTAssertEqual(skew, 10)
        // Observing, hiding and reading keep working too.
        let observation = TrafficObservation(sequence: 1, observedAt: date(86_391), sent: 5, received: 7)
        try await store.observe(flowID: "flow-b", userID: 501, observation, now: date(86_391))
        let snapshot = try await store.snapshot(viewerUID: 501, now: date(86_392))
        XCTAssertEqual(snapshot.connections.count, 2)
        try await store.hide(flowID: "flow-b", userID: 501, now: date(86_393))
    }

    /// Pins invariants.md D42. The correct rule: an archive whose watermark is a day ahead still records after it is restored.
    func testRestoredArchiveWithWatermarkAheadStillRecords() async throws {
        let key = SymmetricKey(data: Data(repeating: 0x01, count: 32))
        let store = try ConnectionHistoryStore()
        try await store.open(descriptor("flow-a", started: 86_400), now: date(86_400))
        let restored = try ConnectionHistoryStore.restore(encryptedArchive: try await store.encryptedArchive(using: key), using: key)
        var error: Error?
        do { try await restored.open(descriptor("flow-b", started: 100), now: date(100)) } catch let thrown { error = thrown }
        XCTAssertNil(error)
    }

    /// BUG-MON-03: a hidden baseline whose flow never reported closed is retired like a visible one.
    func testHiddenBaselineOfAFlowThatNeverClosedIsRetired() async throws {
        let store = try ConnectionHistoryStore(limits: HistoryLimits(maximumHiddenBaselines: 1, closedDetailRetentionSeconds: 100))
        try await store.open(descriptor("flow-a", started: 0), now: date(0))
        try await store.observe(flowID: "flow-a", userID: 501, TrafficObservation(sequence: 1, observedAt: date(1), sent: 1, received: 1), now: date(1))
        try await store.hide(flowID: "flow-a", userID: 501, now: date(2))
        try await store.open(descriptor("flow-b", started: 1000), now: date(1000))
        try await store.hide(flowID: "flow-b", userID: 501, now: date(1001))
    }
}
