import PortsTestSupport
import XCTest
import PolicyWire

@testable import ConnectionHistory

/// DIP-MON-02: an operation without `now:` reads the store's injected clock, never `Date()`.
final class ClockInjectionTests: XCTestCase {
    func testOperationsWithoutNowReadTheInjectedClock() async throws {
        let clock = ManualClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let store = try ConnectionHistoryStore(clock: clock)
        let descriptor = ConnectionDescriptor(
            flowID: "f", userID: 501, processInstanceID: "p", executablePath: "/x", remoteAddress: "203.0.113.1", startedAt: clock.now(),
            historicalVerdict: .allowed)
        try await store.open(descriptor)
        var watermark = await store.state.watermark
        XCTAssertEqual(watermark, clock.now())
        clock.advance(by: 90)
        try await store.observe(flowID: "f", userID: 501, TrafficObservation(sequence: 1, observedAt: clock.now(), sent: 3, received: 4))
        let view = try await store.snapshot(viewerUID: 501)
        XCTAssertEqual(view.totalTraffic, TrafficCounter(sent: 3, received: 4))
        watermark = await store.state.watermark
        XCTAssertEqual(watermark, clock.now())
        clock.advance(by: 10)
        try await store.hide(flowID: "f", userID: 501)
        watermark = await store.state.watermark
        XCTAssertEqual(watermark, clock.now())
    }

    func testAnExplicitNowStillWins() async throws {
        let clock = ManualClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let store = try ConnectionHistoryStore(clock: clock)
        let early = Date(timeIntervalSince1970: 1_700_000_000)
        _ = try await store.snapshot(viewerUID: 501, now: early)
        let watermark = await store.state.watermark
        XCTAssertEqual(watermark, early)
    }
}
