import Foundation
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// The app's connection to the policy service: when its pin is complete, how it connects and how it pins the installed service.
@MainActor struct ServiceConnectionTests {
    /// Gives `Bundle(for:)` a class to find the test bundle by.
    private final class BundleAnchor {}

    @Test("a configuration is rejected until its pin is complete")
    func configurationIsRejectedUntilItsPinIsComplete() {
        let s = ServiceConnection()
        #expect(!s.configured)
        s.serviceName = "local.openconnection.policy"
        #expect(!s.configured)
        s.developerTeam = "ABCDE12345"
        s.serviceBundleIdentifier = "local.openconnection.policy"
        #expect(s.configured)
        s.useExactDevelopmentHash = true
        #expect(!s.configured)
        s.developmentHash = String(repeating: "ab", count: 20)
        #expect(s.configured)
        s.developmentHash = String(repeating: "zz", count: 20)
        #expect(!s.configured)
        s.useExactDevelopmentHash = false
        s.serviceName = "bad name!"
        #expect(!s.configured)
    }

    @Test("connecting without a configuration does not attempt")
    func connectingWithoutAConfigurationDoesNotAttempt() {
        let s = ServiceConnection()
        s.connect()
        #expect(!s.authenticated)
        #expect(s.status.contains("connection details of the background service are not valid"))
        #expect(!s.busy)
        s.disconnect()
        #expect(s.status.contains("Disconnected"))
    }

    @Test("a signed app pins the installed service of its own team")
    func signedAppPinsTheInstalledServiceOfItsOwnTeam() {
        let s = ServiceConnection()
        #expect(!s.useInstalledService(team: "short"))
        #expect(!s.useInstalledService(team: "abcde12345"))
        #expect(!s.configured)
        #expect(s.useInstalledService(team: "ABCDE12345"))
        #expect(s.serviceName == "local.openconnection.policy.agent")
        #expect(s.serviceBundleIdentifier == "local.openconnection.daemon")
        #expect(s.developerTeam == "ABCDE12345")
        #expect(s.privilegedService)
        #expect(s.reconnectAutomatically)
        #expect(s.configured)
        #expect(ServiceConnection.signingTeam(of: Bundle(for: BundleAnchor.self)) == nil, "a test bundle carries no signing team")
    }

    /// Pins invariants.md X30: after a failed request the app reconnects after three seconds, and it starts out knowing no service.
    @Test("the connection retries after three seconds")
    func connectionRetriesAfterThreeSeconds() {
        let connection = ServiceConnection()
        #expect(connection.retryDelay == 3)
        #expect(!connection.reconnectAutomatically, "only the installed-service setup turns the retry on")
        #expect(connection.useInstalledService(team: "ABCDE12345"))
        #expect(connection.reconnectAutomatically)
    }

    @Test("a service that stays away is asked less often, and still well within the half minute a question waits")
    func aServiceThatStaysAwayIsAskedLessOften() {
        let connection = ServiceConnection()
        #expect(connection.pause(afterTries: 1) == 0.5, "macOS has it back within a second")
        #expect(connection.pause(afterTries: 2) == 3)
        #expect(connection.pause(afterTries: ServiceConnection.quickRetries) == 3)
        #expect(connection.pause(afterTries: ServiceConnection.quickRetries + 1) == 10)
    }

    @Test("a service that stays away is started again after a minute, and then every half hour")
    func aServiceThatStaysAwayIsStartedAgain() {
        #expect((1...400).filter(ServiceConnection.isSilence) == [20, 200, 380])
    }

    @Test("a poll asked for while one is under way comes right after it, and only once")
    func aPollAskedForDuringOneIsNotLost() async {
        let clock = ManualClock()
        let connection = ServiceConnection(clock: clock)
        // Nothing waits yet, as while a poll runs.
        connection.pollSoon()
        var passed = 0
        let waits = Task {
            for _ in 0..<2 where await connection.waitForNextPoll() { passed += 1 }
        }
        await clock.waitForSleepers()
        #expect(passed == 1, "the first wait was skipped, the second one sleeps")
        connection.pollSoon()
        await until("the second wait ends when asked") { passed == 2 }
        waits.cancel()
        await waits.value
    }
}
