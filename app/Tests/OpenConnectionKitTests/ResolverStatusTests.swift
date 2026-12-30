import Testing

@testable import OpenConnectionKit

/// What a resolver is doing, as the DNS pane shows it. Which status applies is `DNSSettingsFollower`'s.
struct ResolverStatusTests {
    @Test("a status has its words, and only a server the proxy uses is live")
    func statusHasItsWordsAndOnlyAUsedServerIsLive() {
        let all = [ResolverStatus.active, .idle, .applying, .notApplied, .inactive]
        #expect(all.map(\.text) == ["Active", "Idle", "Applying…", "Not applied", "Inactive"])
        #expect(all.map(\.isLive) == [true, true, false, false, false])
    }
}
