import SwiftUI
import PolicyCore

/// The one menu for a site, or for connections to sites: the same entries in the same order wherever a person right-clicks.
///
/// Use `SiteMenu(host: "ads.example.com", app: path)` inside `.contextMenu` or `Menu`. `app` is the program path and may be left out; with
/// `ruleID` the menu knows which list or rule decided. For several rows, pass `[SiteTarget]`.
///
/// - `on` is the page the menu stands on, so that it does not offer to go where the person already is.
/// - `why` adds "Why?" when no rule of the person's own is behind the site. Present the answer with `.whySheet(_:)`.
/// - `decided` tells the host that "Allow" or "Block" was picked, so that the row can show it at once.
/// - `extra` follows at the end, for what only this place offers.
struct SiteMenu<Extra: View>: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(TemporaryVerdicts.self) private var verdicts
    @Environment(ChangeHistory.self) private var history
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(DestinationsScreenModel.self) private var destinations
    @Environment(Navigator.self) private var navigator
    let targets: [SiteTarget]
    var page: MainSection?
    var why: (() -> Void)?
    var decided: ((Action) -> Void)?
    @ViewBuilder let extra: () -> Extra

    init(
        _ targets: [SiteTarget], on page: MainSection? = nil, why: (() -> Void)? = nil, decided: ((Action) -> Void)? = nil,
        @ViewBuilder extra: @escaping () -> Extra
    ) {
        self.targets = targets
        self.page = page
        self.why = why
        self.decided = decided
        self.extra = extra
    }

    private var actions: SiteActions { SiteActions(repository: repository, verdicts: verdicts, history: history) }

    var body: some View {
        let locked = settingsStore.editingLocked
        Section("Allow") {
            Button("For 5 Minutes") { pick(.allow) { actions.allow(targets, for: .fiveMinutes) } }
            Button("Always") { pick(.allow) { actions.allow(targets, for: .permanent) } }
        }
        .disabled(locked || !actions.canAllow(targets))
        if targets.allSatisfy({ $0.app != nil }) {
            Button("Block for This App") { pick(.deny) { actions.blockForApp(targets) } }.disabled(locked)
        }
        Button("Block for Every App") { pick(.deny) { actions.blockEveryApp(targets) } }.disabled(locked)
        Divider()
        if let one = targets.first, targets.count == 1 {
            if actions.ownRule(one) {
                Button("Show Rule") { navigator.showRules(for: one.host) }
            } else if let why {
                Button("Why?", action: why)
            }
            if page != .activity { Button("Show on the Map") { destinations.showOnMap(site: one.host, app: one.app) } }
            if page != .destinations { Button("Show in History") { destinations.showInHistory(site: one.host, app: one.app) } }
        }
        Button("Copy Name") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(Set(targets.map(\.host)).sorted().joined(separator: "\n"), forType: .string)
        }
        extra()
    }

    private func pick(_ action: Action, _ change: () -> Void) {
        change()
        decided?(action)
    }
}

extension SiteMenu where Extra == EmptyView {
    init(_ targets: [SiteTarget], on page: MainSection? = nil, why: (() -> Void)? = nil, decided: ((Action) -> Void)? = nil) {
        self.init(targets, on: page, why: why, decided: decided) { EmptyView() }
    }
    init(host: String, app: String? = nil, ruleID: String? = nil, on page: MainSection? = nil) {
        self.init([SiteTarget(host: host, app: app, ruleID: ruleID)], on: page)
    }
}

extension View {
    /// The answer to "Why?" picked in a menu, which has no button to hang a popover on.
    func whySheet(_ connection: Binding<MonitorConnection?>) -> some View { sheet(item: connection) { WhySheet(connection: $0) } }
}

private struct WhySheet: View {
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(\.dismiss) private var dismiss
    let connection: MonitorConnection
    @State private var reason: ConnectionReason?
    @State private var problem: String?
    var body: some View {
        VStack(alignment: .trailing, spacing: 12) {
            WhyContent(connection: connection, reason: reason, problem: problem).frame(maxWidth: .infinity, alignment: .leading)
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(Theme.Spacing.pt16).frame(width: 340)
        .task {
            do { reason = try await mirror.reason(for: connection) } catch { problem = errorText(error) }
        }
    }
}
