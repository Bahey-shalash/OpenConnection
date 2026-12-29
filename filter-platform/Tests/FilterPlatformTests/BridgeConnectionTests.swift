import Foundation
import Testing

@testable import FilterPlatform

/// The provider's link to the service on its own (SRP-PLAT-01): running, connected, backing off.
struct BridgeConnectionTests {
    /// F09: the pause doubles from 2 s and stays at 5 s, because a filter set to block lets nothing through meanwhile;
    /// one retry is scheduled at a time; a connected bridge starts it over.
    @Test("the retry delay doubles and a connection resets it")
    func theRetryDelayDoublesAndAConnectionResetsIt() {
        var connection = BridgeConnection()
        #expect(connection.scheduleRetry() == nil, "nothing is retried before the start")
        connection.start()
        var delays: [TimeInterval] = []
        for _ in 0..<6 {
            delays.append(connection.scheduleRetry() ?? -1)
            #expect(connection.scheduleRetry() == nil, "one retry at a time")
            connection.retryFired()
        }
        #expect(delays == [2, 4, 5, 5, 5, 5])
        #expect(connection.accept(FakeDecisionBridge()) == true)
        #expect(connection.scheduleRetry() == 2)
    }

    /// Only one bridge is connected; a stop lets go of it and refuses the next; only the connected bridge can be dropped.
    @Test("one bridge is connected until it fails or the provider stops")
    func oneBridgeIsConnectedUntilItFailsOrTheProviderStops() {
        var connection = BridgeConnection()
        let first = FakeDecisionBridge()
        let second = FakeDecisionBridge()
        #expect(connection.accept(first) == false, "not started")
        connection.start()
        #expect(connection.canConnect)
        #expect(connection.accept(first) == true)
        #expect(!connection.canConnect)
        #expect(connection.accept(second) == false, "another bridge is connected")
        #expect(connection.drop(second) == false)
        #expect(connection.drop(first) == true)
        #expect(connection.drop(first) == false, "already let go")
        #expect(connection.accept(second) == true)
        #expect(connection.stop() === second)
        #expect(!connection.isRunning)
        #expect(connection.bridge == nil)
        #expect(connection.accept(first) == false)
    }
}
