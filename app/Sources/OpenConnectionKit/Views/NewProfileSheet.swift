import PolicyCore
import SwiftUI

/// The sheet that makes a profile. What was typed and not made is there again at the next opening.
struct NewProfileSheet: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ProfileController.self) private var profiles
    @Environment(QuickControls.self) private var controls
    @Environment(RulesScreenModel.self) private var screen
    @Environment(ChangeHistory.self) private var history
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool
    @State private var form = NewProfileForm()
    @State private var blank = NewProfileForm()
    @State private var resumed = false
    @State private var error: String?
    var onCreated: (Profile) -> Void
    private var valid: Bool { !form.name.trimmingCharacters(in: .whitespaces).isEmpty && screen.profileNameProblem(form.name) == nil }

    var body: some View {
        SheetPage(
            "New Profile", text: "A profile adds its own rules while it is on, for example at work or on the road.",
            problem: screen.profileNameProblem(form.name) ?? error
        ) {
            CardSection {
                RowField("Name", prompt: "Untitled Profile", text: $form.name).focused($nameFocused)
                ValueRow("Apps you have not decided about") {
                    Picker("Apps you have not decided about", selection: $form.mode) {
                        ForEach(OperationMode.allCases, id: \.self) { Text(verbatim: $0.shortTitle).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                RowSwitch("Turn it on now", isOn: Binding(get: { form.active && maySwitch }, set: { form.active = $0 })).disabled(!maySwitch)
            }
            networkCard
        } buttons: {
            if resumed {
                StartOverButton {
                    screen.newProfileDraft.clear()
                    Motion.run(.standard) { (form, resumed) = (blank, false) }
                }
            }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Create Profile") { create() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!valid)
        }
        .onAppear {
            blank = controls.newProfileForm
            (form, resumed) = screen.newProfileDraft.kept.map { ($0, true) } ?? (blank, false)
            nameFocused = true
        }
        .onChange(of: form) { screen.newProfileDraft.keep(form, isBlank: form == blank) }
    }
    private var maySwitch: Bool { settingsStore.settings.security.allowProfileSwitching }
    private var networkCard: some View {
        CardSection("Turns On by Itself on These Networks") {
            ForEach(form.networks, id: \.self) { ssid in
                HStack {
                    Label {
                        Text(verbatim: ssid).lineLimit(1)
                    } icon: {
                        Image(systemName: "wifi").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Motion.run(.standard) { form.networks.removeAll { $0 == ssid } }
                    } label: {
                        Image(systemName: "minus.circle")
                    }.buttonStyle(.borderless).named(tr("Remove Network"), for: ssid)
                }
            }
            HStack {
                TextField("Name of a Wi-Fi network", text: $form.newSSID).accessibilityLabel("Name of a Wi-Fi network").textFieldStyle(.roundedBorder)
                    .onSubmit(addSSID)
                Button("Add", action: addSSID).accessibilityLabel("Add Network").disabled(form.newSSID.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !settingsStore.settings.profiles.automaticSwitching {
                HStack {
                    Text("Switching with the network is off.").font(.callout).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Turn On") { Motion.run(.standard) { settingsStore.settings.profiles.automaticSwitching = true } }.controlSize(.small)
                        .disabled(settingsStore.editingLocked)
                }
            }
        }
    }
    private func addSSID() { Motion.run(.standard) { form.addTypedNetwork() } }
    private func create() {
        form.addTypedNetwork()
        do {
            // Turning it on belongs to the same step, so that Undo does not leave a profile that is gone switched on.
            let profile = try history.perform(tr("New Profile")) {
                let profile = try profiles.create(name: form.name, mode: form.mode, networks: form.networks.map { NetworkMatch(wifiSSID: $0) })
                if form.active && maySwitch { controls.activateProfile(profile.id) }
                return profile
            }
            screen.newProfileDraft.clear()
            onCreated(profile)
            dismiss()
        } catch { self.error = errorText(error) }
    }
}
