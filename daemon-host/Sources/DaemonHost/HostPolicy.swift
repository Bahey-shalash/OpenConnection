import Foundation

/// The host's fixed limits and default delays, with their units, in one place. Values the settings file or the environment can override
/// name the default here; the rules of the settings file (its ranges and size) read their limits from here too.
public enum HostPolicy {
    /// Delay before the first geolocation check after start, in seconds.
    public static let geoStartDelay: TimeInterval = 120
    /// Gap between geolocation checks, in seconds. The updater decides whether a check finds anything due (monthly), so most do nothing.
    public static let geoCheckInterval: TimeInterval = 6 * 3600
    /// The shortest gap between geolocation checks the scheduler accepts, in seconds.
    public static let geoMinimumCheckInterval: TimeInterval = 60
    /// Longest sleep of the online-list scheduler when nothing is due, in seconds.
    public static let subscriptionMaximumIdle: TimeInterval = 3600
    /// Shortest wait between two passes of the online-list scheduler, in seconds.
    public static let subscriptionMinimumGap: TimeInterval = 5
    /// How many online-list runs the scheduler remembers.
    public static let subscriptionRunHistoryLimit = 200
    /// Between two looks for rules whose lifetime is over.
    public static let endedRulesInterval: TimeInterval = 600
    /// Waits, in seconds and each after the one before, between the looks for a network's router in the first seconds after joining.
    public static let routerLooks: [TimeInterval] = [0.5, 1, 2, 4]
    /// Longest wait before a network change that could not be applied is tried again, in seconds.
    public static let networkRetryLimit: TimeInterval = 300
    /// Timeout for one geolocation download request, and for the whole download, in seconds.
    public static let geoRequestTimeout: TimeInterval = 60
    public static let geoTotalTimeout: TimeInterval = 1_800
    /// Largest settings file the daemon reads, in bytes.
    public static let settingsFileLimit = 65_536
    /// Seconds between history checkpoints: the accepted range of `historySaveIntervalSeconds`.
    public static let historySaveIntervalRange: ClosedRange<UInt32> = 1...3600
    /// Seconds between prompt-deadline checks: the accepted range of `expiryIntervalSeconds`.
    public static let expiryIntervalRange: ClosedRange<UInt32> = 1...60
    /// Longest Mach service label, in bytes.
    public static let machServiceLabelByteLimit = 128
    /// Permission bits of the directories the host creates for its own stores.
    public static let storeDirectoryMode: UInt16 = 0o700
}
