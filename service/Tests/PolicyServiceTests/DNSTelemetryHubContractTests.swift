import XCTest
import Foundation
@testable import PolicyService
import PolicyWire
import PolicyWireTestSupport

/// The DNS dashboard and log hub with its shipped defaults.
final class DNSTelemetryHubContractTests: XCTestCase {
    /// Pins invariants.md X42: metrics go stale after 30 s, logging stays on 120 s after a query, and the query limit is 1 to 1,000.
    func testDefaults() async throws {
        let clock = MutableClock()
        let hub = DNSTelemetryHub(clock: clock.clock)
        XCTAssertEqual(hub.staleAfter, 30)
        XCTAssertEqual(hub.loggingKeepAlive, 120)
        for limit in [0, 1_001] {
            XCTAssertThrowsError(try hub.query(DNSLogFilter(), limit: limit, viewer: 501, includeOthers: false), "\(limit)") {
                XCTAssertEqual($0 as? ServiceReplyError, .invalid("Limit must be 1...1000"))
            }
        }
        XCTAssertFalse(hub.loggingActive, "nobody asked and nobody is subscribed")
        _ = try hub.query(DNSLogFilter(), limit: 1, viewer: 501, includeOthers: false)
        _ = try hub.query(DNSLogFilter(), limit: 1_000, viewer: 501, includeOthers: false)
        clock.advance(119)
        XCTAssertTrue(hub.loggingActive)
        clock.advance(1)
        XCTAssertFalse(hub.loggingActive, "120 s after the last query")
        _ = await hub.ingestMetrics(WireGoldenFixtures.metricsReport)
        clock.advance(30)
        XCTAssertFalse(hub.metricsSnapshot().stale, "30 s is not yet stale")
        clock.advance(1)
        XCTAssertTrue(hub.metricsSnapshot().stale)
    }
}
