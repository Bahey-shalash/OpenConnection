import Foundation

/// The provider's link to the policy service (SRP-PLAT-01): whether the provider runs, the bridge it hands flows to, and the back-off
/// between attempts to reach the service, which doubles from 2 to 30 seconds and starts over once a bridge connects. A value
/// confined to the provider's queue; the provider makes the bridges and the timers.
struct BridgeConnection {
    static let firstRetryDelay: TimeInterval = 2
    static let maximumRetryDelay: TimeInterval = 30

    /// The connected bridge, until it fails or the provider stops.
    private(set) var bridge: (any DecisionBridge)?
    /// `startFilter` has run and `stopFilter` has not.
    private(set) var isRunning = false
    private var retryScheduled = false
    private var retryDelay = Self.firstRetryDelay

    /// A new bridge may be made: the provider runs and none is connected.
    var canConnect: Bool { isRunning && bridge == nil }

    mutating func start() {
        isRunning = true
        retryDelay = Self.firstRetryDelay
    }
    /// The filter settings were refused: the provider does not run.
    mutating func startFailed() { isRunning = false }
    /// Stops running and lets go of the bridge, which the caller stops.
    mutating func stop() -> (any DecisionBridge)? {
        isRunning = false
        defer { bridge = nil }
        return bridge
    }

    /// Takes a bridge that has started. False when it is not wanted any more (stopped, or another one connected first).
    mutating func accept(_ candidate: any DecisionBridge) -> Bool {
        guard canConnect else { return false }
        bridge = candidate
        retryDelay = Self.firstRetryDelay
        return true
    }
    /// Lets go of `failed` if it is the connected bridge. False for a bridge already replaced or let go.
    mutating func drop(_ failed: any DecisionBridge) -> Bool {
        guard let bridge, bridge === failed else { return false }
        self.bridge = nil
        return true
    }

    /// The pause before the next attempt, or nil when none is due (stopped, or one is already scheduled). Doubles the next one.
    mutating func scheduleRetry() -> TimeInterval? {
        guard isRunning, !retryScheduled else { return nil }
        retryScheduled = true
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, Self.maximumRetryDelay)
        return delay
    }
    /// The scheduled pause has ended.
    mutating func retryFired() { retryScheduled = false }
}
