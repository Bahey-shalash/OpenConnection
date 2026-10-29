import Foundation

/// The replay-protection fact of the update check: the newest feed time ever accepted. A signed feed older than that is a replay of
/// an older release list and is refused. It is not a user setting. The update controller is its only writer, and resetting the user's
/// preferences leaves it alone (SRP-UPD-02).
public struct FeedTrustState: Codable, Equatable, Sendable {
    /// Newest feed `generatedAt` ever accepted.
    public var newestFeedDate: Date?
    public init(newestFeedDate: Date? = nil) { self.newestFeedDate = newestFeedDate }

    /// Whether a feed generated at `date` is older than one already accepted.
    public func isReplay(_ date: Date) -> Bool { newestFeedDate.map { date < $0 } ?? false }
}

/// Where the feed trust state is kept. Both calls throw when the stored state exists but cannot be read, or the new state cannot be
/// written, so replay protection never starts again from defaults and a newer feed date is never lost silently (BUG-UPD-03).
public protocol FeedTrustStore: AnyObject, Sendable {
    func loadTrust() throws -> FeedTrustState
    func saveTrust(_ trust: FeedTrustState) throws
}

/// What the update controller keeps between launches: the user's preferences, which the app also writes, and the feed trust state,
/// which only the controller writes.
public typealias UpdateStateStore = PreferencesStore & FeedTrustStore
