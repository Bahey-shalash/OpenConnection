import SwiftUI
import PolicyCore
import PolicyWire

extension Action {
    var title: String {
        switch self {
        case .allow: tr("Allow")
        case .deny: tr("Block")
        case .ask: tr("Ask")
        }
    }
    var symbol: String {
        switch self {
        case .allow: "checkmark.circle.fill"
        case .deny: "xmark.circle.fill"
        case .ask: "questionmark.circle.fill"
        }
    }
    /// The verdict's colour for words and symbols.
    var tint: Color {
        switch self {
        case .allow: Theme.allow
        case .deny: Theme.deny
        case .ask: Theme.ask
        }
    }
    /// The verdict's colour behind white symbols and words.
    var fill: Color {
        switch self {
        case .allow: Theme.allowFill
        case .deny: Theme.denyFill
        case .ask: Theme.askFill
        }
    }
}
/// What each operation mode is called and shown as. `allCases` is the one list of modes the pickers offer.
extension OperationMode {
    /// The symbol of the mode in the lists of modes.
    var symbol: String {
        switch self {
        case .interactive: "bell.fill"
        case .silentAllow: "checkmark"
        case .silentDeny: "hand.raised.fill"
        }
    }
    /// Short names for the toolbar: what happens to a connection that no rule covers.
    var shortTitle: String {
        switch self {
        case .interactive: tr("Ask")
        case .silentAllow: tr("Allow")
        case .silentDeny: tr("Block")
        }
    }
    var title: String {
        switch self {
        case .interactive: tr("Ask About Apps Without a Rule")
        case .silentAllow: tr("Allow Apps Without a Rule")
        case .silentDeny: tr("Block Apps Without a Rule")
        }
    }
    /// What happens to a new app, as a promise in one sentence.
    var promise: String {
        switch self {
        case .interactive: tr("Apps you have not decided about have to ask you before they connect.")
        case .silentAllow: tr("Apps you have not decided about may connect. Trackers and everything you blocked stay blocked.")
        case .silentDeny: tr("Only apps you allowed may connect.")
        }
    }
    var detail: String {
        switch self {
        case .interactive: tr("Asks about every connection that no rule covers.")
        case .silentAllow: tr("Allows connections that no rule covers, without asking.")
        case .silentDeny: tr("Blocks connections that no rule covers, without asking.")
        }
    }
}
extension LogLevel { var title: String { tr(rawValue.capitalized) } }
extension Direction { var title: String { self == .incoming ? tr("Incoming") : tr("Outgoing") } }
extension Transport { var title: String { rawValue.uppercased() } }
extension DestinationKind {
    var title: String {
        switch self {
        case .any: tr("Any site")
        case .host: tr("Hostname")
        case .domain: tr("Domain")
        case .ip: tr("IP address")
        case .cidr: tr("IP range (CIDR)")
        case .localNetwork: tr("Local network")
        case .multicast: tr("Multicast addresses")
        case .broadcast: tr("Broadcast addresses")
        case .bonjour: tr("Bonjour names")
        }
    }
}
extension LifetimeKind {
    var title: String {
        switch self {
        case .forever: tr("Forever")
        case .once: tr("Once")
        case .untilDate: tr("Until date")
        case .untilProcessExit: tr("Until the app quits")
        case .untilLogout: tr("Until logout")
        case .untilRestart: tr("Until restart")
        case .untilLogin: tr("Until login")
        }
    }
}

/// One thing to know about the page, above its content.
struct Banner: View {
    /// Something to look at, something that does not work, or just news.
    enum Kind { case warning, problem, news }
    let text: String
    var kind = Kind.warning
    private var tint: Color {
        switch kind {
        case .warning: Theme.ask
        case .problem: Theme.deny
        case .news: .accentColor
        }
    }
    var body: some View {
        Label {
            Text(verbatim: tr(text)).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: kind == .news ? "info.circle" : "exclamationmark.triangle.fill").foregroundStyle(tint)
        }.font(.callout).padding(Theme.Spacing.pt10).frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.pt8)).textSelection(.enabled)
            .spoken(kind == .problem ? tr(text) : nil)
    }
}

extension View {
    /// Command-F goes to the search field.
    func findShortcut(_ searching: FocusState<Bool>.Binding) -> some View {
        background { Button("Search") { searching.wrappedValue = true }.keyboardShortcut("f", modifiers: .command).opacity(0).accessibilityHidden(true) }
    }
    /// Shows `message` in an alert when set.
    func errorAlert(_ message: Binding<String?>) -> some View {
        alert("Something went wrong", isPresented: Binding(get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } })) {
            Button("OK", role: .cancel) { message.wrappedValue = nil }
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
extension DestinationKind {
    static let editable: [DestinationKind] = [.any, .host, .domain, .ip, .cidr, .localNetwork, .multicast, .broadcast, .bonjour]
}
