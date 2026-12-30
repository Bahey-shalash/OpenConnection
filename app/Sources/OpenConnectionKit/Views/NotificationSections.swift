import SwiftUI

/// Which events send a notification, and the sound of the rules that play one.
struct NotificationSections: View {
    @Environment(SettingsStore.self) private var settingsStore
    private static let heading = "Tell Me When"
    var body: some View {
        @Bindable var store = settingsStore
        CardSection(Self.heading) {
            CheckBlock("a question was answered for me", heading: Self.heading, isOn: $store.settings.notifications.alertTimeout)
            CheckBlock("a blocklist keeps failing to update", heading: Self.heading, isOn: $store.settings.notifications.listFailures)
            CheckBlock("the profile changed with the network", heading: Self.heading, isOn: $store.settings.notifications.profileSwitching)
            CheckBlock("a rule that sends a notification applies", heading: Self.heading, isOn: $store.settings.notifications.enableShowNotificationRules)
            HStack {
                Toggle("a rule that plays a sound applies", isOn: $store.settings.notifications.enablePlaySoundRules).toggleStyle(.checkbox)
                    .accessibilityLabel(Text(verbatim: tr(Self.heading) + " " + tr("a rule that plays a sound applies")))
                Spacer(minLength: 8)
                Picker("Sound", selection: $store.settings.notifications.soundName) {
                    ForEach(["Default", "Glass", "Ping", "Pop"], id: \.self) { Text(verbatim: tr($0)).tag($0) }
                }.labelsHidden().fixedSize().disabled(!store.settings.notifications.enablePlaySoundRules)
            }
        }
    }
}
