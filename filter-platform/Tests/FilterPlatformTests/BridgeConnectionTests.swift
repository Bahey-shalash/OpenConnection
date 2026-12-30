import Foundation
import Testing

@testable import FilterPlatform

/// The provider's link to the service on its own (SRP-PLAT-01): running, connected, backing off.
struct BridgeConnectionTests {
    /// F09: the first attempt after a loss comes at once, because launchd starts the next service at once; the pauses grow to 5 s. One retry
    /// is scheduled at a time.
    @Test("the first attempt comes at once and the pauses grow")
    func theFirstAttemptComesAtOnceAndThePausesGrow() {
        var connection = BridgeConnection()
        #expect(connection.scheduleRetry() == nil, "nothing is retried before the start")
        connection.start(at: 0)
        var pauses: [TimeInterval] = []
        for _ in 0..<7 {
            pauses.append(connection.scheduleRetry() ?? -1)
            #expect(connection.scheduleRetry() == nil, "one retry at a time")
            connection.retryFired()
        }
        #expect(pauses == [0, 0.25, 0.5, 1, 2, 5, 5])
    }

    /// One wait of three seconds for each outage. A connection that breaks within ten seconds belongs to the outage before it, so a service
    /// that keeps crashing neither holds the Mac up again nor is asked again at once.
    @Test("flows wait three seconds in one outage, and only a connection that lasted ends it")
    func flowsWaitThreeSecondsInOneOutage() {
        var connection = BridgeConnection()
        let bridge = FakeDecisionBridge()
        #expect(connection.holdLeft(at: 0) < 0, "nothing waits before the start")
        connection.start(at: 100)
        #expect(connection.holdLeft(at: 100) == 3)
        #expect(connection.scheduleRetry() == 0)
        connection.retryFired()
        #expect(connection.accept(bridge, at: 101) && connection.drop(bridge, at: 102))
        #expect(connection.holdLeft(at: 102) == 1, "the rest of the same wait")
        #expect(connection.scheduleRetry() == 0.25)
        connection.retryFired()
        #expect(connection.accept(bridge, at: 103) && connection.drop(bridge, at: 112.5))
        #expect(connection.holdLeft(at: 112.5) < 0, "9.5 s were not enough")
        #expect(connection.scheduleRetry() == 0.5)
        connection.retryFired()
        #expect(connection.accept(bridge, at: 113) && connection.drop(bridge, at: 123))
        #expect(connection.holdLeft(at: 123) == 3, "a new outage")
        #expect(connection.scheduleRetry() == 0)
    }

    /// Only one bridge is connected; a stop lets go of it and refuses the next; only the connected bridge can be dropped.
    @Test("one bridge is connected until it fails or the provider stops")
    func oneBridgeIsConnectedUntilItFailsOrTheProviderStops() {
        var connection = BridgeConnection()
        let first = FakeDecisionBridge()
        let second = FakeDecisionBridge()
        #expect(connection.accept(first, at: 0) == false, "not started")
        connection.start(at: 0)
        #expect(connection.canConnect)
        #expect(connection.accept(first, at: 0) == true)
        #expect(!connection.canConnect)
        #expect(connection.accept(second, at: 0) == false, "another bridge is connected")
        #expect(connection.drop(second, at: 0) == false)
        #expect(connection.drop(first, at: 0) == true)
        #expect(connection.drop(first, at: 0) == false, "already let go")
        #expect(connection.accept(second, at: 0) == true)
        #expect(connection.stop() === second)
        #expect(!connection.isRunning)
        #expect(connection.bridge == nil)
        #expect(connection.accept(first, at: 0) == false)
    }
}
