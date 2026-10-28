import PolicyCore
import XCTest

@testable import SubscriptionUpdater

/// What a new online list is by default and what `validate` accepts. The app's 86,400 s default is set by the app, not by this type.
final class SubscriptionConfigDefaultsTests: XCTestCase {
    private func config(url: String = "https://lists.example.com/a.txt", interval: TimeInterval = 3600) -> SubscriptionConfig {
        SubscriptionConfig(id: "s", url: url, kind: .blocklist, groupID: "g", updateInterval: interval)
    }

    /// Pins invariants.md M21: defaults are replace group, new allow rules disabled, active, manual interval; the minimum is 3,600 s.
    func testDefaultsAndMinimumInterval() throws {
        let value = SubscriptionConfig(id: "s", url: "https://lists.example.com/a.txt", kind: .blocklist, groupID: "g")
        XCTAssertEqual(value.strategy, .replaceGroup)
        XCTAssertTrue(value.disableNewAllowRules)
        XCTAssertTrue(value.active)
        XCTAssertEqual(value.updateInterval, SubscriptionConfig.manualInterval)
        XCTAssertEqual(SubscriptionConfig.minimumInterval, 3600)
        XCTAssertNoThrow(try config(interval: 3600).validate())
        XCTAssertNoThrow(try config(interval: 0).validate(), "manual")
        XCTAssertThrowsError(try config(interval: 3599).validate())
        XCTAssertThrowsError(try config(interval: .infinity).validate())
    }

    /// Pins invariants.md M21: an https URL without credentials or fragment.
    func testURLMustBeHTTPSWithoutCredentialsOrFragment() {
        XCTAssertNoThrow(try config().validate())
        for bad in ["http://lists.example.com/a.txt", "https://user:pw@lists.example.com/a.txt", "https://lists.example.com/a.txt#frag", "ftp://x/y"] {
            XCTAssertThrowsError(try config(url: bad).validate(), bad)
        }
    }
}
