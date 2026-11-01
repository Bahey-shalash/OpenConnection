import XCTest
@testable import OpenConnectionKit

/// Model facts that views rely on: the Block All state behind its banner, and what an online list does by default.
@MainActor final class BlockAllAndSubscriptionDefaultsTests: XCTestCase {
    /// Pins invariants.md U21: the banner follows `blockAllTraffic`, which the toolbar, the menu and the setting share.
    func testBlockAllTrafficIsOneSettingSharedByTheToolbarAndTheMenu() {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        XCTAssertFalse(model.controls.blockAllTraffic)
        XCTAssertFalse(model.store.settings.general.blockAllTraffic)
        model.controls.blockAllTraffic = true
        XCTAssertTrue(model.store.settings.general.blockAllTraffic)
        model.store.settings.general.blockAllTraffic = false
        XCTAssertFalse(model.controls.blockAllTraffic, "the setting and the switch are one state")
    }

    /// Pins invariants.md U23: an online list is added with the manual schedule unless Weekly or Monthly is chosen.
    func testAnOnlineListIsAddedWithTheManualScheduleByDefault() async throws {
        XCTAssertEqual(SubscriptionInterval.manual.rawValue, 0)
        let backend = FakeBackend()
        let store = makeStore()
        await store.attach(backend)
        let info = try await store.mirror.addSubscription(url: "https://lists.example.org/ads.txt", name: "Ads", kind: .blocklist)
        XCTAssertEqual(info.descriptor.updateIntervalSeconds, 0, "downloaded when added, then only on Update Now")
        let weekly = try await store.mirror.addSubscription(url: "https://lists.example.org/more.txt", name: "More", kind: .blocklist, interval: .weekly)
        XCTAssertEqual(weekly.descriptor.updateIntervalSeconds, 604_800)
    }
}
