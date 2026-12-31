import SwiftUI
import PolicyCore
import PolicyWire

/// Public lists offered as one-click subscriptions. Nothing is downloaded until Subscribe is pressed.
struct SuggestedListsCard: View {
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(SettingsStore.self) private var settingsStore
    let commands: SubscriptionCommands

    var body: some View {
        ToolCard(title: "Suggested Public Lists") {
            ForEach(SuggestedSubscription.Purpose.allCases, id: \.self) { purpose in
                Text(verbatim: purpose.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                ForEach(BuiltInBlocklists.suggestions(for: purpose)) { item in
                    suggestion(item, subscribed: mirror.status.subscriptions.contains { $0.descriptor.url == item.url })
                }
            }
            ToolNote("Lists that come with OpenConnection are already on this Mac. You find them on the Blocking page.")
        }
    }
    private func suggestion(_ item: SuggestedSubscription, subscribed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: "hand.raised.fill").foregroundStyle(.white).frame(width: 28, height: 28).background(
                    Theme.Kind.blocklist.tint.gradient, in: RoundedRectangle(cornerRadius: Theme.Radius.pt7)
                ).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: item.name).font(.callout.weight(.semibold)).lineLimit(1).help(item.name)
                    Text(verbatim: tr(item.summary)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }.accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                if subscribed {
                    Label("Added", systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(Theme.allow).transition(.card)
                } else if commands.isBusy(item.url) {
                    ProgressView().controlSize(.small)
                    Text("Adding…").font(.callout).foregroundStyle(.secondary)
                } else {
                    Button(commands.results[item.url] == nil ? tr("Add") : tr("Try Again")) { add(item) }
                        .disabled(!mirror.isRemote || settingsStore.editingLocked)
                        .named(commands.results[item.url] == nil ? tr("Add") : tr("Try Again"), for: item.name)
                }
            }
            if !subscribed, let outcome = commands.results[item.url] { ProblemText(outcome.text) }
        }
        .contextMenu {
            Button("Copy Address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.url, forType: .string)
            }
        }
    }
    private func add(_ item: SuggestedSubscription) {
        Task { await commands.run(item.url) { _ = try await mirror.addSubscription(url: item.url, name: item.name, kind: .blocklist, interval: .weekly) } }
    }
}
