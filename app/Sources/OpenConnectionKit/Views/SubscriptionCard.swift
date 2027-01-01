import SwiftUI
import PolicyCore
import PolicyWire

/// One list the service keeps up to date: what it is, how it stands, and what can be done with it.
struct SubscriptionCard: View {
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    let info: SubscriptionInfo
    let commands: SubscriptionCommands
    /// Asks whether to remove it.
    let remove: () -> Void

    @State private var memory = RowMemory()
    private var name: String {
        let id = info.descriptor.groupID
        return memory.text("name", isThere: repository.groupMetadata[id] != nil) { repository.groupName(id) }
    }

    var body: some View {
        ToolCard {
            title
            facts
            if let e = info.shownError { Banner(text: tr("Last update failed: %@", e)) }
            actions
        }
        .contextMenu {
            Button("Copy Address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(info.descriptor.url, forType: .string)
            }
            Button(updateWord) { update(force: false) }.disabled(commands.isBusy(info.descriptor.id))
            Button("Remove…", role: .destructive) { remove() }.disabled(settingsStore.editingLocked)
        }
    }

    /// The one word for updating, on the button and in the menu.
    private var updateWord: String {
        info.lastError == nil && commands.results[info.descriptor.id]?.failed != true ? tr("Update Now") : tr("Try Again")
    }

    private var title: some View {
        HStack(spacing: 10) {
            Image(systemName: info.descriptor.kind == .blocklist ? "hand.raised.fill" : "folder.fill").font(
                .system(size: Theme.FontSize.pt15, weight: .semibold)
            )
            .foregroundStyle(.white)
            .frame(width: 32, height: 32).background(
                (info.descriptor.kind == .blocklist ? Theme.Kind.blocklist : .group).tint.gradient, in: RoundedRectangle(cornerRadius: Theme.Radius.pt8)
            )
            .accessibilityLabel(info.descriptor.kind == .blocklist ? "Blocklist" : "Rule Group")
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name).font(.headline).lineLimit(1).accessibilityAddTraits(.isHeader)
                Text(verbatim: info.descriptor.url).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            Spacer(minLength: 8)
            PillBadge(text: tr(SubscriptionText.phase(info)), tint: phaseTint)
            NamedSwitch(
                tr("Active") + ", " + name,
                isOn: Binding(
                    get: { info.descriptor.active },
                    set: { on in run { try await mirror.setSubscriptionActive(info, active: on) } })
            )
            .disabled(settingsStore.editingLocked)
        }
    }
    private var facts: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 2) {
            GridRow {
                Text("Rules").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(value: SubscriptionPresentation.rulesText(info), of: "Rules")
            }
            GridRow {
                Text("Last success").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(value: SubscriptionPresentation.lastSuccessText(info), of: "Last success")
            }
            GridRow {
                Text("Next update").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(value: SubscriptionPresentation.nextUpdateText(info), of: "Next update")
            }
            GridRow {
                Text("Schedule").foregroundStyle(.secondary).accessibilityHidden(true)
                schedulePicker
            }
            if let counts = Optional(SubscriptionText.parseCounts(info)), !counts.isEmpty {
                GridRow {
                    Text("Parsed").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(value: counts.joined(separator: " · "), of: "Parsed")
                }
            }
            // A blocklist has no allow rules, although the wish is stored with it.
            if info.descriptor.kind != .blocklist, info.descriptor.disableNewAllowRules {
                GridRow {
                    Text("Review").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text("New allow rules arrive disabled.")
                }
            }
        }.font(.callout)
    }
    private var actions: some View {
        HStack {
            Button(updateWord) { update(force: false) }.named(updateWord, for: name)
            Button("Update Without Cache") { update(force: true) }.named(tr("Update Without Cache"), for: name)
            if commands.isBusy(info.descriptor.id) {
                ProgressView().controlSize(.small)
            } else if let outcome = commands.results[info.descriptor.id], !outcome.repeats(info.shownError) {
                Label {
                    Text(verbatim: outcome.text).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: outcome.failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                }
                .font(.callout).foregroundStyle(outcome.failed ? Theme.deny : Theme.allow).transition(.card).spoken(outcome.text)
            }
            Spacer()
            Button("Remove…", role: .destructive) { remove() }.named(tr("Remove"), for: name).disabled(settingsStore.editingLocked)
        }.disabled(commands.isBusy(info.descriptor.id))
    }

    private var phaseTint: Color {
        switch SubscriptionPresentation.tone(info) {
        case .failing: Theme.deny
        case .healthy: Theme.allow
        case .quiet: .secondary
        }
    }

    /// Only When I Ask, Weekly or Monthly. A list saved with another interval shows it until a new one is picked.
    private var schedulePicker: some View {
        let seconds = info.descriptor.updateIntervalSeconds
        return Picker(
            "Schedule",
            selection: Binding(
                get: { seconds },
                set: { picked in
                    guard let interval = SubscriptionInterval(rawValue: picked) else { return }
                    run { try await mirror.setSubscriptionSchedule(info, interval) }
                })
        ) {
            ForEach(SubscriptionInterval.allCases) { Text($0.title).tag($0.rawValue) }
            if SubscriptionInterval(rawValue: seconds) == nil { Text(verbatim: SubscriptionPresentation.customIntervalText(seconds: seconds)).tag(seconds) }
        }.labelsHidden().fixedSize().named(tr("Schedule"), for: name).disabled(settingsStore.editingLocked)
    }

    private func run(_ work: @escaping () async throws -> Void) {
        Task { await commands.run(info.descriptor.id, work) }
    }
    private func update(force: Bool) {
        Task { await commands.update(info.descriptor.id) { try await mirror.updateSubscription(info, force: force) } }
    }
}
