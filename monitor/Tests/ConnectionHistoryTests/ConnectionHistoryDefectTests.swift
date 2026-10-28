import XCTest
import CryptoKit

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
        XCTExpectFailure("BUG-MON-03: flows that never report closed are never retired, so the table fills up for good")
        XCTAssertNil(error)
    }

    /// Pins invariants.md K32 and D42. The correct rule: a clock stepped backwards does not stop recording.
    func testBackwardsClockStepDoesNotStopRecording() async throws {
        let store = try ConnectionHistoryStore()
        try await store.open(descriptor("flow-a", started: 86_400), now: date(86_400))
        var error: Error?
        do { try await store.open(descriptor("flow-b", started: 86_390), now: date(86_390)) } catch let thrown { error = thrown }
        XCTExpectFailure("BUG-MON-04: every operation throws staleObservation while now is before the watermark")
        XCTAssertNil(error)
    }

    /// Pins invariants.md D42. The correct rule: an archive whose watermark is a day ahead still records after it is restored.
    func testRestoredArchiveWithWatermarkAheadStillRecords() async throws {
        let key = SymmetricKey(data: Data(repeating: 0x01, count: 32))
        let store = try ConnectionHistoryStore()
        try await store.open(descriptor("flow-a", started: 86_400), now: date(86_400))
        let restored = try ConnectionHistoryStore.restore(encryptedArchive: try await store.encryptedArchive(using: key), using: key)
        var error: Error?
        do { try await restored.open(descriptor("flow-b", started: 100), now: date(100)) } catch let thrown { error = thrown }
        XCTExpectFailure("BUG-MON-04: the saved watermark makes the restored store refuse every operation until the clock catches up")
        XCTAssertNil(error)
    }
}
