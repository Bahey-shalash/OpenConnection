import Clocks
import Foundation

/// Where `startProxy` fetches the settings the app stored with the service (the pinned service channel).
protocol DNSStoredSettingsSource: AnyObject, Sendable {
    func storedProxySettings() async throws -> [String: Any]
    func invalidate()
}

/// The settings fetch of a start without options (SRP-PLAT-04). At boot the service may still be starting, so it asks again after a
/// pause, up to `attempts` times, and gives up early when the start is cancelled or `stopped` says the provider is stopping.
struct DNSStoredSettingsFetch: Sendable {
    static let attempts = 15
    /// The pause between two attempts once the start has given up and the proxy runs on the system resolvers.
    static let patientRetryInterval: TimeInterval = 5
    let source: any DNSStoredSettingsSource
    /// The pause between two attempts.
    let retryInterval: TimeInterval
    let clock: any WallClock

    /// The stored settings, or nil when no attempt got them.
    func run(attempts: Int = Self.attempts, stopped: () -> Bool) async -> [String: Any]? {
        for attempt in 0..<attempts where !Task.isCancelled && !stopped() {
            if let settings = try? await source.storedProxySettings() { return settings }
            if attempt + 1 < attempts { try? await clock.sleep(for: retryInterval) }
        }
        return nil
    }

    /// Asks until the service answers, for a proxy that started without its settings. Nil only when the start was cancelled or `stopped`.
    func runUntilAnswered(stopped: () -> Bool) async -> [String: Any]? {
        while !Task.isCancelled && !stopped() {
            if let settings = try? await source.storedProxySettings() { return settings }
            try? await clock.sleep(for: Self.patientRetryInterval)
        }
        return nil
    }
}
