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
        let s = ServiceConnection()
        s.useInstalledService(team: "ABCDE12345")
        s.retryDelay = .milliseconds(50)
        s.serviceName = "local.openconnection.test.missing-\(UUID().uuidString.prefix(8))"
        s.privilegedService = false
        s.connect()
        for _ in 0..<100 where !s.status.contains("retrying") { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(s.status.contains("retrying"), s.status)
        XCTAssertFalse(s.authenticated)
        s.disconnect()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(s.status.contains("Disconnected"), "disconnect ends the retries: \(s.status)")
    }
}
