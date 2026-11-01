import SwiftUI
import PolicyCore
import PolicyWire

struct UpdatePane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(UpdateModel.self) private var updates
    var body: some View {
        @Bindable var store = settingsStore
        let updates = updates
        PaneScaffold(.update) {
            VStack(alignment: .leading, spacing: 22) {
                if let problem = updates.configurationProblem {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                        Note(
                            "Updates are signed, and the app only trusts a feed signed with the key pinned in it. Until a feed address and key are "
                                + "set in the build, nothing is downloaded."
                        )
                    }
                    .padding(Theme.Spacing.pt14).frame(maxWidth: .infinity, alignment: .leading).background(
                        Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
                }
                grid {
                    CheckRow(title: "Check for updates automatically", isOn: $store.settings.update.automaticChecks)
                    SettingsRow(label: "Check") {
                        Picker("Check", selection: $store.settings.update.interval) { ForEach(UpdateInterval.allCases) { Text($0.title).tag($0.rawValue) } }
                            .labelsHidden().fixedSize()
                            .disabled(!store.settings.update.automaticChecks)
                    }
                    SettingsRow(label: "Channel", detail: "Release offers stable builds only. Beta also offers pre-release builds.") {
                        Picker("Channel", selection: $store.settings.update.channel) {
                            Text("Release").tag(UpdateChannel.release)
                            Text("Beta").tag(UpdateChannel.beta)
                        }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    SettingsRow(label: "Version") {
                        Text(verbatim: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? tr("development build"))
                    }
                }
                VStack(spacing: 8) {
                    HStack {
                        Button("Check Now") { Task { await updates.check(force: true) } }.disabled(!updates.isConfigured || updates.isBusy)
                        if case .checking = updates.state { ProgressView().controlSize(.small) }
                        if case .installing = updates.state { ProgressView().controlSize(.small) }
                    }
                    Text(
                        verbatim: tr(
                            "Last checked: %@",
                            store.settings.update.lastChecked.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? tr("Not yet checked"))
                    ).foregroundStyle(.secondary)
                    if let status = updates.statusText, status != updates.configurationProblem {
                        Text(status).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).multilineTextAlignment(.center)
                    }
                }.frame(maxWidth: .infinity)
                if let offer = updates.offer {
                    CardSection("Available Update") {
                        LabeledContent("Version", value: "\(offer.version) (\(offer.build))")
                        if offer.sizeBytes > 0 {
                            LabeledContent("Download size", value: ByteCountFormatter.string(fromByteCount: offer.sizeBytes, countStyle: .file))
                        }
                        if let url = offer.releaseNotesURL { Link("Release Notes", destination: url) }
                        HStack {
                            Button("Install Update") { Task { await updates.installOffered() } }.buttonStyle(.borderedProminent).disabled(updates.isBusy)
                            Button("Skip This Version") { updates.skipOffered() }
                        }
                    }
                }
                if !updates.skipped.isEmpty {
                    CardSection("Skipped Versions") {
                        Text(updates.skipped.joined(separator: ", ")).font(.callout)
                        VStack(alignment: .leading, spacing: 6) {
                            Button("Stop Skipping") { updates.clearSkipped() }
                            Note("A skipped version is not offered again by automatic checks. Check Now still shows it.")
                        }
                    }
                }
                if updates.isConfigured {
                    CardSection("Previous Version") {
                        VStack(alignment: .leading, spacing: 6) {
                            Button("Go Back to the Previous Version") { updates.rollback() }
                            Note("The updater keeps one previous copy of the app after an update.")
                        }
                    }
                }
            }
        }
    }
}
