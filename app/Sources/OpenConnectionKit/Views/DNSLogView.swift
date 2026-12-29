import PolicyWire
import SwiftUI

/// "DNS Encryption Log": live, filterable and pausable.
struct DNSLogView: View {
    @Environment(DNSDashboardModel.self) private var dns
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(RuleRepository.self) private var repository
    @State private var selection: UInt64?
    @State private var scrollToNewest = 0
    private var showUser: Bool { monitor.userScope == .all }

    var body: some View {
        let entries = dns.visibleEntries
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("\(entries.count) of \(dns.entries.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Toggle(isOn: Bindable(dns).blockedOnly) { Label("Blocked", systemImage: "hand.raised") }.toggleStyle(.button).help(
                    "Show only names the DNS proxy blocked")
                Toggle(isOn: Bindable(dns).errorsOnly) { Label("Errors", systemImage: "exclamationmark.triangle") }.toggleStyle(.button).help(
                    "Show only failed requests")
                Button("Clear") { dns.clear() }
                Button {
                    Task { await dns.setPaused(!dns.paused) }
                } label: {
                    Label(dns.paused ? tr("Resume") : tr("Pause"), systemImage: dns.paused ? "play.fill" : "pause.fill")
                }
                .tint(dns.paused ? Theme.ask : nil).help(dns.paused ? "Resume and read what was missed" : "Stop the list from changing")
            }.padding(.horizontal, Theme.Spacing.pt12).padding(.vertical, Theme.Spacing.pt8)
            Divider()
            Group {
                Table(entries.map(DNSLogRow.init), selection: $selection) {
                    TableColumn("Time") { r in
                        let e = r.entry
                        Text(e.time.formatted(.dateTime.hour().minute().second())).monospacedDigit()
                    }.width(64)
                    TableColumn("Site") { r in
                        let e = r.entry
                        Text(verbatim: e.name).lineLimit(1).truncationMode(.middle).help(Text(verbatim: "\(e.name) (\(e.queryType))"))
                    }.width(min: 140, ideal: 210)
                    TableColumn("App") { r in
                        let e = r.entry
                        Text(verbatim: app(e)).lineLimit(1).help(Text(verbatim: e.process ?? ""))
                    }.width(min: 80, ideal: 120)
                    TableColumn("Answer") { r in
                        let e = r.entry
                        let blocked = e.outcome == .blocked
                        Label {
                            Text(status(e)).lineLimit(1)
                        } icon: {
                            Image(systemName: blocked ? "hand.raised.fill" : e.outcome.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(blocked || e.outcome.isError ? Theme.deny : Theme.allow)
                        }
                        .foregroundStyle(blocked || e.outcome.isError ? Theme.deny : .primary).help(status(e))
                    }.width(min: 110, ideal: 140)
                    TableColumn("DNS Server") { r in
                        let e = r.entry
                        Text(verbatim: e.resolver ?? "–").lineLimit(1).truncationMode(.middle).help(Text(verbatim: server(e)))
                    }.width(min: 90, ideal: 130)
                    TableColumn("Details") { r in
                        let e = r.entry
                        let text = blockedText(e) ?? e.message ?? e.answerSummary ?? ""
                        Text(verbatim: text).lineLimit(1).help(text)
                    }
                }
                .contextMenu(forSelectionType: UInt64.self) { ids in
                    Button("Copy") { copy(ids, in: entries) }
                }
                .overlay {
                    if entries.isEmpty {
                        ContentUnavailableView(
                            dns.entries.isEmpty ? tr("No DNS requests yet") : tr("No matching requests"), systemImage: "list.bullet.rectangle",
                            description: Text(dns.entries.isEmpty ? dns.status : tr("Change the search or turn off Errors.")))
                    }
                }
                .background(TableScrollAnchor(token: scrollToNewest))
                .toolbar {
                    ToolbarItem {
                        Button {
                            scrollToNewest += 1
                        } label: {
                            Label("Now", systemImage: "arrow.down.to.line")
                        }.help("Scroll to the newest request").accessibilityLabel("Scroll to the newest request")
                    }
                }
            }
            Divider()
            HStack {
                Text(dns.paused ? tr("Paused. Resume to read what was missed.") : dns.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if dns.missed > 0 { Text("\(dns.missed) entries were lost between reads.").font(.caption).foregroundStyle(Theme.ask) }
                if !dns.loggingActive && dns.subscribed { Text("The proxy is not producing log entries.").font(.caption).foregroundStyle(Theme.ask) }
            }.padding(.horizontal, Theme.Spacing.pt12).padding(.vertical, Theme.Spacing.pt6).background(.bar)
        }
        .searchable(text: Bindable(dns).filterText, prompt: Text("Search site, app or DNS server"))
        .navigationTitle("DNS")
        .frame(minWidth: 780, minHeight: 420)
        .task { await dns.acquire() }
        .onDisappear { Task { await dns.release() } }
    }

    /// "Blocked by Analytics SDKs (*.google-analytics.com)": the list and rule, by name where they still exist.
    private func blockedText(_ e: DNSLogEntry) -> String? {
        guard e.outcome == .blocked else { return nil }
        let group = e.groupID.flatMap { id in repository.groups.first { $0.id == id }?.name }
        let rule = e.ruleID.flatMap { repository.rule($0) }.map(RuleSummary.describe)
        return tr("Blocked by %@", [group, rule].compactMap { $0 }.joined(separator: ": ").nonEmptyOr(tr("a block rule")))
    }
    private func app(_ e: DNSLogEntry) -> String {
        var parts = [e.process.map(AppName.of) ?? "–"]
        if showUser, let u = e.userID { parts.append(tr("User %lld", Int(u))) }
        return parts.joined(separator: " · ")
    }
    /// The server's name with how the lookup went there: "dns.quad9.net · DOH · exception".
    private func server(_ e: DNSLogEntry) -> String {
        [e.resolver, e.dnsProtocol?.rawValue.uppercased(), e.route == .exception ? tr("Exception") : nil, e.usedSecondary ? tr("Backup server used") : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }
    private func status(_ e: DNSLogEntry) -> String {
        e.outcome.title + (e.latencyMilliseconds.map { String(format: " · %.0f ms", $0) } ?? "")
    }
    private func copy(_ ids: Set<UInt64>, in entries: [DNSLogEntry]) {
        let rows = entries.filter { ids.contains($0.sequence) }.map {
            "\($0.time.formatted(.iso8601))\t\($0.name) \($0.queryType)\t\($0.resolver ?? "")\t\($0.dnsProtocol?.rawValue ?? "")"
                + "\t\($0.outcome.rawValue)\t\($0.message ?? "")"
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(rows.joined(separator: "\n"), forType: .string)
    }
}

private extension DNSLogOutcome {
    /// How a lookup ended, in words.
    var title: String {
        switch self {
        case .answered, .truncated: tr("Answered")
        case .timeout: tr("No answer in time")
        case .serverFailure, .notImplemented: tr("Server error")
        case .noResolver: tr("No DNS server")
        case .formatError: tr("Not understood")
        case .refused: tr("Refused")
        case .dropped, .cancelled: tr("Given up")
        case .blocked: tr("Blocked")
        }
    }
}

private struct DNSLogRow: Identifiable {
    let entry: DNSLogEntry
    var id: UInt64 { entry.sequence }
}

private extension String { func nonEmptyOr(_ other: String) -> String { isEmpty ? other : self } }
