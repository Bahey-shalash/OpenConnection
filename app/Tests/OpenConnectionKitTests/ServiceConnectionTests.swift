import PortsTestSupport
import XCTest
@testable import OpenConnectionKit

@MainActor final class ServiceConnectionTests: XCTestCase {
    func testConfigurationIsRejectedUntilPinIsComplete() throws {
        let s = ServiceConnection()
        XCTAssertFalse(s.configured)
        s.serviceName = "local.openconnection.policy"
        XCTAssertFalse(s.configured)
        s.developerTeam = "ABCDE12345"
        s.serviceBundleIdentifier = "local.openconnection.policy"
        XCTAssertTrue(s.configured)
        s.useExactDevelopmentHash = true
        XCTAssertFalse(s.configured)
        s.developmentHash = String(repeating: "ab", count: 20)
        XCTAssertTrue(s.configured)
        s.developmentHash = String(repeating: "zz", count: 20)
        XCTAssertFalse(s.configured)
        s.useExactDevelopmentHash = false
        s.serviceName = "bad name!"
        XCTAssertFalse(s.configured)
    }
    func testConnectWithoutConfigurationDoesNotAttempt() {
        let s = ServiceConnection()
        s.connect()
        XCTAssertFalse(s.authenticated)
        XCTAssertTrue(s.status.contains("Configuration rejected"))
        XCTAssertFalse(s.busy)
        s.disconnect()
        XCTAssertTrue(s.status.contains("Disconnected"))
    }
    func testSignedAppPinsTheInstalledServiceOfItsOwnTeam() {
        let s = ServiceConnection()
        XCTAssertFalse(s.useInstalledService(team: "short"))
        XCTAssertFalse(s.useInstalledService(team: "abcde12345"))
        XCTAssertFalse(s.configured)
        XCTAssertTrue(s.useInstalledService(team: "ABCDE12345"))
        XCTAssertEqual(s.serviceName, "local.openconnection.policy.agent")
        XCTAssertEqual(s.serviceBundleIdentifier, "local.openconnection.daemon")
        XCTAssertEqual(s.developerTeam, "ABCDE12345")
        XCTAssertTrue(s.privilegedService)
        XCTAssertTrue(s.reconnectAutomatically)
        XCTAssertTrue(s.configured)
        XCTAssertNil(ServiceConnection.signingTeam(of: Bundle(for: Self.self)), "a test bundle carries no signing team")
    }
    func testAnUnreachableInstalledServiceIsRetriedUntilDisconnect() async throws {
        let clock = ManualClock()
        let s = ServiceConnection(clock: clock)
        s.useInstalledService(team: "ABCDE12345")
        s.retryDelay = 50
        s.serviceName = "local.openconnection.test.missing-\(UUID().uuidString.prefix(8))"
        s.privilegedService = false
        s.connect()
        // The failed attempt is a real XPC error; the wait before the next one is the retry delay, on the manual clock.
        await clock.waitForSleepers()
        XCTAssertTrue(s.status.contains("retrying"), s.status)
        XCTAssertFalse(s.authenticated)
        clock.advance(by: 49)
        XCTAssertEqual(clock.sleeperCount, 1, "the retry waits for its whole delay")
        s.disconnect()
        XCTAssertEqual(clock.sleeperCount, 0, "disconnect ends the retry wait")
        clock.advance(by: 100)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(s.status.contains("Disconnected"), "disconnect ends the retries: \(s.status)")
    }
    func testTheServiceIsTriedAgainOnceTheRetryDelayHasPassed() async throws {
        let clock = ManualClock()
        let s = ServiceConnection(clock: clock)
        s.useInstalledService(team: "ABCDE12345")
        s.retryDelay = 50
        s.serviceName = "local.openconnection.test.missing-\(UUID().uuidString.prefix(8))"
        s.privilegedService = false
        s.connect()
        await clock.waitForSleepers()
        clock.advance(by: 50)
        // A new attempt fails the same way and waits again, so a sleeper is back on the clock.
        await clock.waitForSleepers()
        XCTAssertEqual(clock.uptime(), 50)
        XCTAssertTrue(s.status.contains("retrying"), s.status)
        s.disconnect()
    }
}
