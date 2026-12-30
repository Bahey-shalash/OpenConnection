import Foundation

/// When to try again to reach the service, for both links to it (the filter's bridge and the DNS proxy's channel): at once after a loss,
/// because launchd has the next service listening within about 0.3 s, then less and less often. Only a connection that lasted starts it
/// over, so a service that crashes again and again is neither hurried nor waited for each time.
struct ReconnectBackoff {
    /// The pause before each attempt; the last one repeats.
    static let pauses: [TimeInterval] = [0, 0.25, 0.5, 1, 2, 5]
    static let provenDuration: TimeInterval = 10
    private var attempts = 0
    private var connectedAt: TimeInterval?

    mutating func connected(at now: TimeInterval) { connectedAt = now }
    /// The connection broke or never came about. True when it had lasted: this is a new outage, not the last one going on.
    mutating func lost(at now: TimeInterval) -> Bool {
        defer { connectedAt = nil }
        guard let connectedAt, now - connectedAt >= Self.provenDuration else { return false }
        attempts = 0
        return true
    }
    mutating func nextPause() -> TimeInterval {
        defer { attempts += 1 }
        return Self.pauses[min(attempts, Self.pauses.count - 1)]
    }
}

/// The provider's link to the policy service (SRP-PLAT-01): whether the provider runs, the bridge it hands flows to, the pauses between
/// attempts to reach the service, and how long flows wait for it in one outage. A value confined to the provider's queue; the provider
/// makes the bridges and the timers. `now` is the clock's uptime everywhere.
struct BridgeConnection {
    /// How long flows wait in one outage, all together and not each. It covers a restart of the service; a longer absence gets the fail
    /// mode, so that nobody is locked off the network by a service that stays away.
    static let holdDuration: TimeInterval = 3

    /// The connected bridge, until it fails or the provider stops.
    private(set) var bridge: (any DecisionBridge)?
    /// `startFilter` has run and `stopFilter` has not.
    private(set) var isRunning = false
    private var retryScheduled = false
    private var backoff = ReconnectBackoff()
    private var holdEnds = -TimeInterval.infinity

    /// A new bridge may be made: the provider runs and none is connected.
    var canConnect: Bool { isRunning && bridge == nil }
    /// How much longer flows may wait for a bridge; not above zero when the time of this outage is used up.
    func holdLeft(at now: TimeInterval) -> TimeInterval { holdEnds - now }

    /// The time until the first connection is an outage like any other.
    mutating func start(at now: TimeInterval) {
        isRunning = true
        backoff = ReconnectBackoff()
        holdEnds = now + Self.holdDuration
    }
    /// The filter settings were refused: the provider does not run.
    mutating func startFailed() { isRunning = false }
    /// Stops running and lets go of the bridge, which the caller stops, and of the scheduled retry, whose timer the caller cancels.
    mutating func stop() -> (any DecisionBridge)? {
        isRunning = false
        retryScheduled = false
        defer { bridge = nil }
        return bridge
    }

    /// Takes a bridge that has started. False when it is not wanted any more (stopped, or another one connected first).
    mutating func accept(_ candidate: any DecisionBridge, at now: TimeInterval) -> Bool {
        guard canConnect else { return false }
        bridge = candidate
        backoff.connected(at: now)
        return true
    }
    /// Lets go of `failed` if it is the connected bridge. False for a bridge already replaced or let go.
    mutating func drop(_ failed: any DecisionBridge, at now: TimeInterval) -> Bool {
        guard let bridge, bridge === failed else { return false }
        self.bridge = nil
        if backoff.lost(at: now) { holdEnds = now + Self.holdDuration }
        return true
    }

    /// The pause before the next attempt, or nil when none is due (stopped, or one is already scheduled).
    mutating func scheduleRetry() -> TimeInterval? {
        guard isRunning, !retryScheduled else { return nil }
        retryScheduled = true
        return backoff.nextPause()
    }
    /// The scheduled pause has ended.
    mutating func retryFired() { retryScheduled = false }
}
