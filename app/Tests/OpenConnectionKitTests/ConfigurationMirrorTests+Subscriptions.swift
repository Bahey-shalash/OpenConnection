@testable import OpenConnectionKit
import Foundation
import Testing

extension ConfigurationMirrorTests {
    /// Pins invariants.md U23: an online list is added with the manual schedule unless Weekly or Monthly is chosen.
    @Test("an online list is added with the manual schedule unless weekly or monthly is chosen")
    func onlineListIsAddedWithTheManualScheduleByDefault() async throws {
        #expect(SubscriptionInterval.manual.rawValue == 0)
        let backend = FakeBackend()
        let store = makeStore()
        await store.attach(backend)
        let info = try await store.mirror.addSubscription(url: "https://lists.example.org/ads.txt", name: "Ads", kind: .blocklist)
        #expect(info.descriptor.updateIntervalSeconds == 0, "downloaded when added, then only on Update Now")
        let weekly = try await store.mirror.addSubscription(url: "https://lists.example.org/more.txt", name: "More", kind: .blocklist, interval: .weekly)
        #expect(weekly.descriptor.updateIntervalSeconds == 604_800)
    }
}
