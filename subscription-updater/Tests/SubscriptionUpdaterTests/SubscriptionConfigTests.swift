import Foundation
import PolicyCore
import Testing

@testable import SubscriptionUpdater

/// What a new online list is by default, what `validate` accepts and when the next update falls. The app's 86,400 s default is set by the
/// app, not by this type.
struct SubscriptionConfigTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func config(url: String = "https://lists.example.com/a.txt", interval: TimeInterval = 3600) -> SubscriptionConfig {
        SubscriptionConfig(id: "s", url: url, kind: .blocklist, groupID: "g", updateInterval: interval)
    }

    /// Pins invariants.md M21: defaults are replace group, new allow rules disabled, active, manual interval; the minimum is 3,600 s.
    @Test("the defaults are replace-group, manual, active, and the minimum interval is an hour")
    func defaultsAndMinimumInterval() {
        let value = SubscriptionConfig(id: "s", url: "https://lists.example.com/a.txt", kind: .blocklist, groupID: "g")
        #expect(value.strategy == .replaceGroup)
        #expect(value.disableNewAllowRules)
        #expect(value.active)
        #expect(value.updateInterval == SubscriptionConfig.manualInterval)
        #expect(SubscriptionConfig.minimumInterval == 3600)
        #expect(throws: Never.self) { try config(interval: 3600).validate() }
        #expect(throws: Never.self, "manual") { try config(interval: 0).validate() }
        #expect(throws: (any Error).self) { try config(interval: 3599).validate() }
        #expect(throws: (any Error).self) { try config(interval: .infinity).validate() }
    }

    /// Pins invariants.md M21: an https URL without credentials or fragment.
    @Test("the URL must be https without credentials or a fragment")
    func urlMustBeHTTPSWithoutCredentialsOrFragment() {
        #expect(throws: Never.self) { try config().validate() }
    }

    @Test(
        "a URL that is not plain https is refused",
        arguments: ["http://lists.example.com/a.txt", "https://user:pw@lists.example.com/a.txt", "https://lists.example.com/a.txt#frag", "ftp://x/y"])
    func badURLIsRefused(bad: String) {
        #expect(throws: (any Error).self, "\(bad)") { try config(url: bad).validate() }
    }

    @Test("the next automatic update follows the interval and a manual list has none")
    func nextAutomaticUpdateFollowsTheIntervalAndAManualListHasNone() {
        var config = SubscriptionConfig(id: "a", url: "https://lists.example.com/a.txt", kind: .blocklist, groupID: "g", updateInterval: 7200)
        #expect(config.nextScheduledUpdate(after: now) == now.addingTimeInterval(7200))
        config.updateInterval = SubscriptionConfig.manualInterval
        #expect(config.nextScheduledUpdate(after: now) == nil)
    }
}
