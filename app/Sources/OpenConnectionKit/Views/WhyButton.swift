import SwiftUI
import PolicyCore

/// "Why?" beside a connection: which list or rule decides about it, and what would happen without that.
struct WhyButton: View {
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(Navigator.self) private var navigator
    @Environment(RulesScreenModel.self) private var screen
    @Environment(RuleRepository.self) private var repository
    let connection: MonitorConnection
    @State private var isShown = false
    @State private var reason: ConnectionReason?
    @State private var problem: String?

    var body: some View {
        Button("Why?") { isShown = true }
            .accessibilityLabel(Text(verbatim: tr("Why? %@", connection.displayHost)))
            .popover(isPresented: $isShown, arrowEdge: .bottom) {
                WhyContent(connection: connection, reason: reason, problem: problem, way: way).padding(Theme.Spacing.pt16).frame(
                    width: 340, alignment: .leading
                )
                // Again after a change of the rules, which may come from the Allow menu right here.
                .task(id: mirror.knownRevision) { await read() }
                .motion(.standard, value: reason)
            }
    }
    private var way: WhyWay? {
        reason?.decidedBy.flatMap { WhyWay($0, screen: screen, repository: repository, navigator: navigator, close: { isShown = false }) }
    }
    private func read() async {
        do {
            reason = try await mirror.reason(for: connection)
            problem = nil
        } catch { problem = errorText(error) }
    }
}

/// The answer to "Why?", or why there is none.
struct WhyContent: View {
    let connection: MonitorConnection
    let reason: ConnectionReason?
    let problem: String?
    /// The way to what made the decision.
    var way: WhyWay?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AppAndPlace(path: connection.processPath, place: connection.displayHost)
            Divider()
            if let reason {
                let earlier = reason.earlier(connection)
                if let earlier {
                    Text(verbatim: earlier).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                    Text("What your rules say now:").font(.callout).foregroundStyle(.secondary)
                }
                Text(verbatim: reason.title).fontWeight(.medium).foregroundStyle(reason.access.action.tint).fixedSize(horizontal: false, vertical: true)
                ForEach(reason.details, id: \.self) { Text(verbatim: $0).font(.callout).fixedSize(horizontal: false, vertical: true) }
                if earlier == nil { Text("This is what your rules say now.").font(.callout).foregroundStyle(.secondary) }
                if let way { Button(way.title, action: way.go) }
                if connection.outcome == .denied {
                    if reason.access == .allow {
                        Text("The next time the app tries, it gets through.").font(.callout).fixedSize(horizontal: false, vertical: true)
                    } else {
                        // Knowing why, the next thing to want is to let it through.
                        AllowMenu(connection: connection)
                    }
                }
            } else if let problem {
                Text(verbatim: problem).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .spoken(reason?.title ?? problem)
    }
}

/// From the answer to "Why?" to the rule, the list, the profile or the setting that made the decision.
@MainActor struct WhyWay {
    let title: String
    let go: () -> Void

    /// nil when there is nothing to show: a rule or a list this app does not have.
    init?(
        _ decider: ConnectionReason.Decider, screen: RulesScreenModel, repository: RuleRepository, navigator: Navigator, close: @escaping () -> Void = {}
    ) {
        let open: (MainDestination) -> Void
        open = { destination in
            close()
            navigator.open(destination)
        }
        switch decider {
        case .rule(let id):
            guard repository.rule(id) != nil else { return nil }
            title = tr("Show Rule")
            go = {
                close()
                navigator.open(.rules(.all)) {
                    screen.showsInspector = true
                    _ = screen.reveal(id, in: .all)
                }
            }
        case .list(let group, let entry, let site):
            guard repository.blocklists.contains(where: { $0.id == group }) else { return nil }
            title = tr("Show List")
            go = {
                close()
                navigator.open(.rules(.blocklist(group))) {
                    // An entry the app does not hold by itself is found by its name.
                    if screen.reveal(entry, in: .blocklist(group)) == .elsewhere { screen.search = site ?? "" }
                }
            }
        case .blockEverything, .protectionOff:
            title = tr("Show Home")
            go = { open(.home) }
        case .appleApps:
            title = tr("Show Setting")
            go = {
                close()
                navigator.showSettings(.general)
            }
        case .noRule(let profile):
            // While a profile is on, its own choice decides.
            title = profile == nil ? tr("Show Setting") : tr("Show Profile")
            go = { open(profile == nil ? .home : .profiles) }
        }
    }
}

/// What went wrong, until the person clicks it away.
struct DismissibleProblem: View {
    let text: String
    let dismiss: () -> Void
    init(_ text: String, dismiss: @escaping () -> Void) {
        self.text = text
        self.dismiss = dismiss
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            ProblemText(text)
            Spacer(minLength: 8)
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.secondary).frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Close").help("Close")
        }
        .transition(.card)
    }
}
