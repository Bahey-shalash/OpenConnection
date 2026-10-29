import XCTest
import Foundation
import PortsTestSupport
@testable import FilterPlatform

/// The held-flow rules on their own, without NetworkExtension (SRP-PLAT-01, TST-PLAT-01). The provider tests pin the same rules
/// through `handleNewFlow`.
final class FlowDecisionTableTests: XCTestCase {
    private let clock = ManualClock()
    private func timer() -> ClockTimer { ClockTimer(after: 60, clock: clock, queue: .main) {} }
    private func table(holding ids: [UUID]) -> FlowDecisionTable<String> {
        var table = FlowDecisionTable<String>()
        for id in ids { table.hold(id, flow: id.uuidString, timeout: timer()) }
        return table
    }

    /// F03: the 257th flow is refused as `pendingFull`; a flow already held is refused as `duplicateFlow`.
    func testTheTableHolds256FlowsAndRefusesDuplicates() {
        let ids = (0..<256).map { _ in UUID() }
        var table = table(holding: Array(ids.dropLast()))
        XCTAssertNil(table.refusal(for: ids[255]))
        XCTAssertEqual(table.refusal(for: ids[0]), .duplicateFlow)
        table.hold(ids[255], flow: "last", timeout: timer())
        XCTAssertEqual(table.count, 256)
        XCTAssertEqual(table.refusal(for: UUID()), .pendingFull)
    }

    /// K33 (BUG-PLAT-05): an answer that comes before `handleNewFlow` returns is kept for it to return; nothing is resumed.
    func testAnAnswerBeforeTheReturnIsReturnedByHandleNewFlow() {
        let id = UUID()
        var table = table(holding: [id])
        XCTAssertNil(table.answer(id, with: .deny), "not paused yet: handleNewFlow returns it")
        XCTAssertNil(table.answer(id, with: .allow), "a second answer changes nothing")
        XCTAssertEqual(table.returnFromNewFlow(id), .verdict(.deny))
        XCTAssertFalse(table.holds(id))
    }

    /// F11: after the pause the first answer resumes the flow once; a late or duplicate one finds nothing.
    func testThePausedFlowIsResumedByTheFirstAnswerOnly() {
        let id = UUID()
        var table = table(holding: [id])
        XCTAssertEqual(table.returnFromNewFlow(id), .pause)
        XCTAssertEqual(table.answer(id, with: .allow), id.uuidString)
        XCTAssertNil(table.answer(id, with: .deny))
        XCTAssertEqual(table.returnFromNewFlow(id), .released)
    }

    /// F09, F10: a failed bridge leaves the flows without an answer to the fail mode, and a stop lets go of every flow.
    func testUnansweredFlowsAndRemoveAll() {
        let answered = UUID()
        let paused = UUID()
        let waiting = UUID()
        var table = table(holding: [answered, paused, waiting])
        _ = table.answer(answered, with: .allow)
        XCTAssertEqual(table.returnFromNewFlow(paused), .pause)
        XCTAssertEqual(Set(table.unanswered), [paused, waiting])
        XCTAssertEqual(Set(table.removeAll()), [answered, paused, waiting])
        XCTAssertEqual(table.count, 0)
        XCTAssertEqual(Mirror(reflecting: table).children.count, 0, "the table reflects as its held flows")
    }

    /// F08: the backstop is 30 s for TCP and 8 s for every other transport.
    func testTheBackstopIsThirtySecondsForTCPAndEightOtherwise() {
        XCTAssertEqual(FlowDecisionTable<String>.backstop(for: .tcp), 30)
        for transport in [CapturedFlow.Transport.udp, .icmp, .other] { XCTAssertEqual(FlowDecisionTable<String>.backstop(for: transport), 8) }
    }
}

/// The provider's link to the service on its own (SRP-PLAT-01): running, connected, backing off.
final class BridgeConnectionTests: XCTestCase {
    /// F09: the pause doubles from 2 s and stays at 30 s; one retry is scheduled at a time; a connected bridge starts it over.
    func testTheRetryDelayDoublesAndAConnectionResetsIt() {
        var connection = BridgeConnection()
        XCTAssertNil(connection.scheduleRetry(), "nothing is retried before the start")
        connection.start()
        var delays: [TimeInterval] = []
        for _ in 0..<6 {
            delays.append(connection.scheduleRetry() ?? -1)
            XCTAssertNil(connection.scheduleRetry(), "one retry at a time")
            connection.retryFired()
        }
        XCTAssertEqual(delays, [2, 4, 8, 16, 30, 30])
        XCTAssertTrue(connection.accept(FakeDecisionBridge()))
        XCTAssertEqual(connection.scheduleRetry(), 2)
    }

    /// Only one bridge is connected; a stop lets go of it and refuses the next; only the connected bridge can be dropped.
    func testOneBridgeIsConnectedUntilItFailsOrTheProviderStops() {
        var connection = BridgeConnection()
        let first = FakeDecisionBridge()
        let second = FakeDecisionBridge()
        XCTAssertFalse(connection.accept(first), "not started")
        connection.start()
        XCTAssertTrue(connection.canConnect)
        XCTAssertTrue(connection.accept(first))
        XCTAssertFalse(connection.canConnect)
        XCTAssertFalse(connection.accept(second), "another bridge is connected")
        XCTAssertFalse(connection.drop(second))
        XCTAssertTrue(connection.drop(first))
        XCTAssertFalse(connection.drop(first), "already let go")
        XCTAssertTrue(connection.accept(second))
        XCTAssertTrue(connection.stop() === second)
        XCTAssertFalse(connection.isRunning)
        XCTAssertNil(connection.bridge)
        XCTAssertFalse(connection.accept(first))
    }
}
