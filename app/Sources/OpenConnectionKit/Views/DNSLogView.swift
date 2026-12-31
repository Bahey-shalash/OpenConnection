import PolicyWire
import SwiftUI

/// "DNS Encryption Log": live, filterable and pausable.
struct DNSLogView: View {
    @Environment(DNSDashboardModel.self) private var dns
    @State private var problem: String?
    @FocusState private var searching: Bool

    var body: some View {
        let rows = dns.logRows
        VStack(spacing: 0) {
            DNSLogBar(rows: rows, problem: $problem)
            Divider()
            DNSLogTable(rows: rows)
            Divider()
            DNSLogFooter()
        }
        .searchable(text: Bindable(dns).filterText, prompt: Text("Search site, app or DNS server"))
        .searchFocused($searching).findShortcut($searching)
        .navigationTitle("DNS")
        .frame(minWidth: 780, minHeight: 420)
        .errorAlert($problem)
        .task { await dns.acquire() }
        .onDisappear { Task { await dns.release() } }
    }
}

/// Above the list: how much of it is shown, "Allow" and "Block" for the picked rows, the filters and pause.
private struct DNSLogBar: View {
    @Environment(DNSDashboardModel.self) private var dns
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ChangeHistory.self) private var history
    let rows: [DNSLogRow]
    @Binding var problem: String?

    var body: some View {
        let picked = rows.filter { dns.selection.contains($0.id) }.map(\.entry)
        HStack(spacing: 10) {
            Text("\(rows.count) of \(dns.entries.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            actionButton(picked, block: false)
            actionButton(picked, block: true)
            Divider().frame(height: 16)
            Toggle(isOn: Bindable(dns).blockedOnly) { Label("Only Blocked", systemImage: "hand.raised") }.toggleStyle(.button).help(
                "Show only names the DNS proxy blocked")
            Toggle(isOn: Bindable(dns).errorsOnly) { Label("Only Errors", systemImage: "exclamationmark.triangle") }.toggleStyle(.button).help(
                "Show only failed requests")
            Button("Clear") { dns.clear() }
            pauseButton
        }.padding(.horizontal, Theme.Spacing.pt12).padding(.vertical, Theme.Spacing.pt8)
    }

    private var pauseButton: some View {
        Button {
            Task { await dns.setPaused(!dns.paused) }
        } label: {
            Label {
                MorphingText(dns.paused ? tr("Resume") : tr("Pause"))
            } icon: {
                Image(systemName: dns.paused ? "play.fill" : "pause.fill").contentTransition(.symbolEffect(.replace))
            }
        }.motion(.word, value: dns.paused)
            .tint(dns.paused ? Theme.ask : nil).help(dns.paused ? "Resume and read what was missed" : "Stop the list from changing")
    }

    /// "Allow" and "Block" for the picked rows. The word says so once it is done.
    private func actionButton(_ picked: [DNSLogEntry], block: Bool) -> some View {
        let done = !picked.isEmpty && picked.allSatisfy { repository.siteAccess(of: $0) == (block ? .blocked : .allowed) }
        let title = block ? (done ? tr("Blocked") : tr("Block for Every App")) : (done ? tr("Allowed") : tr("Allow"))
        return Button {
            do {
                try DNSSiteActions.change(picked, block: block, in: repository, locked: settingsStore.editingLocked, history: history)
            } catch { problem = errorText(error) }
        } label: {
            MorphingText(title)
        }
        .disabled(DNSSiteActions.changeable(picked, block: block, in: repository, locked: settingsStore.editingLocked).isEmpty).motion(.word, value: title)
        .help(block ? "Blocks the picked sites for every app" : "Lets the picked sites through your lists")
    }
}

/// Below the list: what the log is doing, and what it could not read.
private struct DNSLogFooter: View {
    @Environment(DNSDashboardModel.self) private var dns
    @Environment(Navigator.self) private var navigator
    var body: some View {
        HStack {
            Text(dns.paused ? tr("Paused. Resume to read what was missed.") : dns.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if dns.missed > 0 { Text("\(dns.missed) entries were lost between reads.").font(.caption).foregroundStyle(Theme.ask) }
            if !dns.loggingActive && dns.subscribed {
                Text("The proxy is not producing log entries.").font(.caption).foregroundStyle(Theme.ask)
                Button("Open System…") { navigator.open(.status()) }.controlSize(.small)
            }
            Button("DNS Settings…") { navigator.showSettings(.dns) }.controlSize(.small)
        }.padding(.horizontal, Theme.Spacing.pt12).padding(.vertical, Theme.Spacing.pt6).background(.bar)
    }
}
