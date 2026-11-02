import Foundation
import PolicyCore
import Testing
@testable import OpenConnectionKit

/// Profile switching as the graph wires it: the notification, the alert queue's new-network prompt and the name check.
/// (Moved here from the `AppGraphTests+ProfileSwitching` placeholder.)
extension ProfileControllerTests {
    @Test("the profile switch notification follows the setting")
    func profileSwitchNotificationFollowsTheSetting() throws {
        let n = RecordingNotifier()
        let model = AppGraph.testing(notifier: n)
        let p = try model.profiles.create(name: "Café", networks: [NetworkMatch(wifiSSID: "CafeNet")])
        model.store.settings.profiles.automaticSwitching = true
        model.profiles.networkChanged(NetworkContext(wifiSSID: "CafeNet"))
        #expect(n.posted.first?.kind == .profileSwitch)
        #expect(n.posted.first?.body.contains("Café") == true)
        model.store.settings.notifications.profileSwitching = false
        try model.profiles.activate(nil)
        model.profiles.networkChanged(NetworkContext(wifiSSID: "CafeNet"))
        #expect(n.posted.count == 1)
        _ = p
    }

    @Test("a new network can be decided later and profile names are checked")
    func newNetworkCanBeDecidedLaterAndProfileNamesAreChecked() throws {
        let model = AppGraph.testing()
        model.store.settings.profiles.automaticSwitching = true
        model.profiles.networkChanged(NetworkContext(wifiSSID: "Library"))
        #expect(model.alerts.queue.nextKind == .newNetwork)
        model.profiles.decideLater()
        #expect(model.alerts.queue.nextKind == nil)
        #expect(throws: ProfileError.emptyName) { try model.profiles.create(name: "  ") }
        _ = try model.profiles.create(name: "Work")
        #expect(throws: ProfileError.duplicateName) { try model.profiles.create(name: "work") }
    }
}
