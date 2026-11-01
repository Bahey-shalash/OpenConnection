import Foundation
import Testing

@testable import OpenConnectionUpdater

/// SRP-UPD-02: the newest accepted feed date is its own state with one owner (the update controller). A feed older than it is a replay.
struct FeedTrustStateTests {
    private let newer = Date(timeIntervalSince1970: 1_800_000_000)
    private let older = Date(timeIntervalSince1970: 1_700_000_000)

    @Test("a feed older than the newest accepted one is a replay")
    func feedOlderThanTheNewestAcceptedOneIsAReplay() {
        let trust = FeedTrustState(newestFeedDate: newer)
        #expect(trust.isReplay(older))
        #expect(!trust.isReplay(newer), "the same feed again is not a replay")
        #expect(!trust.isReplay(newer.addingTimeInterval(1)))
    }

    @Test("with no date accepted yet nothing is a replay")
    func firstRunIsNeverAReplay() { #expect(!FeedTrustState().isReplay(older)) }
}
