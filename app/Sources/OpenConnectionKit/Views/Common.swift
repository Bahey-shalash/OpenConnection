import SwiftUI
import PolicyCore
import PolicyWire

extension Action {
    var title: String {
        switch self {
        case .allow: tr("Allow")
        case .deny: tr("Deny")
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
    var tint: Color {
        switch self {
        case .allow: Theme.allow
        case .deny: Theme.deny
        case .ask: Theme.ask
        }
    }
}
/// What each operation mode is called and shown as. `allCases` is the one list of modes the pickers offer.
extension OperationMode {
    /// The verdict a connection that no rule covers gets: Ask for Alert, Allow for Silent Allow, Deny for Silent Deny.
    var verdict: Action {
        switch self {
        case .interactive: .ask
        case .silentAllow: .allow
        case .silentDeny: .deny
        }
    }
    /// The symbol of the mode in the Control Center's mode list.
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
        case .interactive: tr("Alert")
        case .silentAllow: tr("Silent Allow")
        case .silentDeny: tr("Silent Deny")
        }
    }
    var detail: String {
        switch self {
        case .interactive: tr("Asks about every connection that no rule covers.")
        case .silentAllow: tr("Allows connections that no rule covers, without asking.")
        case .silentDeny: tr("Denies connections that no rule covers, without asking.")
        }
    }
}
extension RatesDisplay { var title: String { tr(rawValue.capitalized) } }
extension LogLevel { var title: String { tr(rawValue.capitalized) } }
extension Direction { var title: String { self == .incoming ? tr("Incoming") : tr("Outgoing") } }
extension Transport { var title: String { rawValue.uppercased() } }
extension DestinationKind {
    var title: String {
        switch self {
        case .any: tr("Any server")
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
        case .untilProcessExit: tr("Until the process quits")
        case .untilLogout: tr("Until logout")
        case .untilRestart: tr("Until restart")
        case .untilLogin: tr("Until login")
        }
    }
}

struct ActionBadge: View {
    let action: Action
    var body: some View { Label(action.title, systemImage: action.symbol).foregroundStyle(action.tint).labelStyle(.titleAndIcon) }
}

struct Banner: View {
    let text: String
    var tint: Color = .orange
    var body: some View {
        Label {
            Text(verbatim: tr(text))
        } icon: {
            Image(systemName: "exclamationmark.triangle")
        }.font(.callout).padding(Theme.Spacing.pt8).frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.pt6)).textSelection(.enabled)
    }
}

struct CountBadge: View {
    let count: Int
    var body: some View { Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
}

extension View {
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
