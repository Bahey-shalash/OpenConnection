import Foundation
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import OpenConnectionKit

/// The retry of a connection to an installed service that is not there. The failed attempt is a real XPC error from the system, so these
/// are integration tests; the wait before the next attempt is the retry delay, on the manual clock.
@Suite(.tags(.integration)) @MainActor struct ServiceConnectionIntegrationTests {
    @Test("an unreachable installed service is retried until the connection is ended")
    func unreachableInstalledServiceIsRetriedUntilTheConnectionIsEnded() async throws {
        let clock = ManualClock()
        let s = ServiceConnection(clock: clock)
        s.useInstalledService(team: "ABCDE12345")
        s.retryDelay = 50
        s.serviceName = "local.openconnection.test.missing-\(UUID().uuidString.prefix(8))"
        s.privilegedService = false
        s.connect()
        // The failed attempt is a real XPC error; the wait before the next one is the retry delay, on the manual clock.
        await clock.waitForSleepers()
        #expect(s.status.contains("Trying again"), "\(s.status)")
        #expect(!s.authenticated)
        clock.advance(by: ServiceConnection.firstRetryDelay / 2)
        #expect(clock.sleeperCount == 1, "the retry waits for its whole delay")
        s.disconnect()
        #expect(clock.sleeperCount == 0, "disconnect ends the retry wait")
        clock.advance(by: 100)
        for _ in 0..<20 { await Task.yield() }
        #expect(s.status.contains("Disconnected"), "disconnect ends the retries: \(s.status)")
    }

    @Test("the service is tried again once the retry delay has passed")
    func serviceIsTriedAgainOnceTheRetryDelayHasPassed() async throws {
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
        #expect(clock.uptime() == 50)
        #expect(s.status.contains("Trying again"), "\(s.status)")
        s.disconnect()
    }

    @Test("a service that stays away for a minute is reported once, and the tries go on")
    func aServiceThatStaysAwayIsReported() async {
        let clock = ManualClock()
        let s = ServiceConnection(clock: clock)
        s.useInstalledService(team: "ABCDE12345")
        s.serviceName = "local.openconnection.test.missing-\(UUID().uuidString.prefix(8))"
        s.privilegedService = false
        var reports: [TimeInterval] = []
        s.onSilence = { reports.append(clock.uptime()) }
        s.connect()
        for _ in 0..<22 {
            await clock.waitForSleepers()
            clock.advance(by: 3)
        }
        await clock.waitForSleepers()
        #expect(reports == [57])
        s.disconnect()
    }
}
