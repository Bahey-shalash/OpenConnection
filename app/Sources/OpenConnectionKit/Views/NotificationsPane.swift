import SwiftUI
import PolicyCore
import PolicyWire

struct NotificationsPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    var body: some View {
        @Bindable var store = settingsStore
        PaneScaffold(.notifications) {
            VStack(alignment: .leading, spacing: 22) {
                CardSection("Rule Actions") {
                    CheckBlock(
                        "Enable “Show notification” rules",
                        detail: "Off: rules no longer notify you.",
                        isOn: $store.settings.notifications.enableShowNotificationRules)
                    VStack(alignment: .leading, spacing: 8) {
                        CheckBlock(
                            "Enable “Play sound” rules",
                            detail:
                                "Off: rules no longer play sounds. The system asks for notification "
                                + "permission the first time one is sent.",
                            isOn: $store.settings.notifications.enablePlaySoundRules)
                        HStack {
                            Text("Sound")
                            Picker("Sound", selection: $store.settings.notifications.soundName) {
                                ForEach(["Default", "Glass", "Ping", "Pop"], id: \.self) { Text(verbatim: tr($0)).tag($0) }
                            }.labelsHidden().fixedSize()
                        }.padding(.leading, Theme.Spacing.pt22).disabled(!store.settings.notifications.enablePlaySoundRules)
                    }
                }
                CardSection("Other Notifications") {
                    CheckBlock(
                        "Automatic profile switching", detail: "Tells you when a new network changed the profile.",
                        isOn: $store.settings.notifications.profileSwitching)
                    CheckBlock(
                        "Blocklist or rule group updates", detail: "Tells you when a list has new entries.",
                        isOn: $store.settings.notifications.subscriptionUpdates)
                    CheckBlock(
                        "Failed blocklist or rule group updates", detail: "Tells you when a list could not be fetched.",
                        isOn: $store.settings.notifications.subscriptionFailures)
                    CheckBlock(
                        "Silent mode connections", detail: "Tells you when a silent mode first denied something.",
                        isOn: $store.settings.notifications.silentModeConnections)
                    CheckBlock(
                        "Connection alert timeout", detail: "Tells you when an alert ran out of time.",
                        isOn: $store.settings.notifications.alertTimeout)
                    CheckBlock(
                        "Denied connections during a system update", detail: "Tells you what was blocked while macOS updated.",
                        isOn: $store.settings.notifications.deniedDuringUpdate)
                    CheckBlock(
                        "Ignored simulated input",
                        detail:
                            "Tells you when input from a script was not accepted.",
                        isOn: $store.settings.notifications.ignoredSimulatedInput)
                }
            }
        }
    }
}
