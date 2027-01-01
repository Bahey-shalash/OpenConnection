import SwiftUI

/// Looking for new versions: automatically or now, what was found, and the way back. A build without a signed feed says so and offers nothing.
struct UpdateSections: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(UpdateModel.self) private var updates
    @State private var asksToGoBack = false
    private var version: String {
        let number = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return number.map { tr("Version %@", $0) } ?? tr("Development build")
    }
    var body: some View {
        @Bindable var store = settingsStore
        CardSection("Updates") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: version)
                    Text(verbatim: statusLine).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .onChange(of: statusLine) { SpokenNews.say(statusLine) }
                }
                Spacer(minLength: 8)
                if updates.isBusy { ProgressView().controlSize(.small) }
                if updates.isConfigured { Button("Check Now") { Task { await updates.check(force: true) } }.disabled(updates.isBusy) }
            }
            if let offer = updates.offer { offered(offer) }
            if updates.isConfigured {
                HStack {
                    Toggle("Check for updates automatically", isOn: $store.settings.update.automaticChecks).toggleStyle(.checkbox)
                    Spacer(minLength: 8)
                    Picker("Check", selection: $store.settings.update.interval) { ForEach(UpdateInterval.allCases) { Text($0.title).tag($0.rawValue) } }
                        .labelsHidden().fixedSize().disabled(!store.settings.update.automaticChecks)
                }
                Picker("Versions", selection: $store.settings.update.channel) {
                    Text("Finished ones only").tag(UpdateChannel.release)
                    Text("Test versions too").tag(UpdateChannel.beta)
                }.fixedSize()
                otherVersions
            }
        }
        .onAppear { updates.lookForPrevious() }
    }
    /// The way back to the version before, and to updates that were skipped.
    private var otherVersions: some View {
        HStack {
            if updates.previousVersion != nil { Text("The version before the last update is kept.").foregroundStyle(.secondary) }
            Spacer(minLength: 8)
            if !updates.skipped.isEmpty { Button("Offer Skipped Versions Again") { updates.clearSkipped() } }
            if updates.previousVersion != nil { Button("Go Back to the Previous Version…") { asksToGoBack = true }.disabled(updates.isBusy) }
        }
        .confirmationDialog(
            Text(verbatim: tr("Go back to version %@?", updates.previousVersion ?? "")), isPresented: $asksToGoBack, titleVisibility: .visible
        ) {
            Button("Go Back") { updates.rollback() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It replaces this version. OpenConnection runs it after you quit and open it again.")
        }
    }
    private var statusLine: String {
        if let problem = updates.configurationProblem { return problem }
        if let status = updates.statusText { return status }
        let last = settingsStore.settings.update.lastChecked?.formatted(date: .abbreviated, time: .shortened)
        return tr("Last checked: %@", last ?? tr("Not yet checked"))
    }
    private func offered(_ offer: UpdateOffer) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: tr("Version %@ is ready to install", updates.written(offer.version))).fontWeight(.medium)
                if let url = offer.releaseNotesURL { Link("What Is New", destination: url) }
            }
            Spacer(minLength: 8)
            Button("Skip This Version") { updates.skipOffered() }
            Button("Install Update") { Task { await updates.installOffered() } }.buttonStyle(.borderedProminent).disabled(updates.isBusy)
        }
    }
}
