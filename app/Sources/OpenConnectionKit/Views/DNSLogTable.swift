import PolicyWire
import PolicyCore
import SwiftUI

/// The lookups themselves. The list holds still while the pointer is on it or rows are picked, and says how many came in since.
struct DNSLogTable: View {
    @Environment(DNSDashboardModel.self) private var dns
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(RuleRepository.self) private var repository
    let rows: [DNSLogRow]
    @State private var pointerOnList = false
    @State private var scrollToNewest = 0
    private var holding: Bool { pointerOnList || dns.hasListedSelection }
    private var showUser: Bool { monitor.userScope == .all }

    var body: some View {
        list.accessibilityLabel("Lookups")
            .contextMenu(forSelectionType: UInt64.self) { menu($0) }
            .onCopyCommand { dns.copied.map { [NSItemProvider(object: $0 as NSString)] } ?? [] }
            .onHover { pointerOnList = $0 }
            .replaced(when: rows.isEmpty) { nothingToShow }
            .overlay(alignment: .top) { newEntries }
            .motion(.lively, value: dns.waiting > 0)
            .background(TableScrollAnchor(token: scrollToNewest, toFirst: dns.sortOrder.first?.order == .reverse))
            .toolbar {
                ToolbarItem {
                    Button {
                        showNewest()
                    } label: {
                        Label("Now", systemImage: "arrow.down.to.line")
                    }.help("Scroll to the newest request").accessibilityLabel("Scroll to the newest request")
                }
            }
            .onChange(of: holding, initial: true) { _, holds in dns.hold(holds) }
            .onDisappear {
                pointerOnList = false
                dns.hold(false)
            }
    }

    private var list: some View {
        @Bindable var model = dns
        return Table(of: DNSLogRow.self, selection: $model.selection, sortOrder: $model.sortOrder) {
            columns
        } rows: {
            ForEach(rows) { row in
                TableRow(row).itemProvider {
                    let provider = NSItemProvider()
                    provider.register(Carried.site(row.name))
                    return provider
                }
            }
        }
    }

    @TableColumnBuilder<DNSLogRow, KeyPathComparator<DNSLogRow>> private var columns: some TableColumnContent<DNSLogRow, KeyPathComparator<DNSLogRow>> {
        TableColumn("Time", value: \.time) { r in
            Text(verbatim: Self.timeText(r.time)).monospacedDigit().lineLimit(1).help(Text(verbatim: r.time.formatted(date: .abbreviated, time: .standard)))
        }.width(min: 64, ideal: 64, max: 150)
        TableColumn("Site", value: \.name) { r in
            let e = r.entry
            Text(verbatim: e.name).lineLimit(1).truncationMode(.middle).help(Text(verbatim: "\(e.name) (\(e.queryType))"))
        }.width(min: 140, ideal: 210)
        TableColumn("App", value: \.app) { r in
            let e = r.entry
            Text(verbatim: app(e)).lineLimit(1).help(Text(verbatim: e.process ?? ""))
        }.width(min: 80, ideal: 120)
        TableColumn("Answer", value: \.answer) { r in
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
        TableColumn("DNS Server", value: \.server) { r in
            let e = r.entry
            Text(verbatim: r.server).lineLimit(1).truncationMode(.middle).help(Text(verbatim: server(e)))
        }.width(min: 90, ideal: 130)
        TableColumn("Details") { r in
            let e = r.entry
            let text = Self.blockedText(e, in: repository) ?? e.details
            Text(verbatim: text).lineLimit(1).help(text)
        }
    }

    @ViewBuilder private func menu(_ ids: Set<UInt64>) -> some View {
        let chosen = rows.filter { ids.contains($0.id) }.map(\.entry)
        if !chosen.isEmpty {
            var seen = Set<String>()
            let targets = chosen.filter { seen.insert(($0.process ?? "") + "\u{1f}" + $0.name.lowercased()).inserted }
                .map { SiteTarget(host: $0.name, app: $0.process, ruleID: $0.ruleID) }
            SiteMenu(targets) {
                Button("Copy") { copy(dns.copyLines(ids)) }
            }
        }
    }

    @ViewBuilder private var nothingToShow: some View {
        if dns.reading {
            ProgressView().controlSize(.small)
        } else if dns.entries.isEmpty || !dns.filtersActive {
            ContentUnavailableView("No lookups yet", systemImage: "list.bullet.rectangle", description: Text(verbatim: dns.status))
        } else {
            ContentUnavailableView {
                Label("Nothing matches these filters", systemImage: "line.3.horizontal.decrease.circle")
            } actions: {
                Button("Reset Filters") { dns.resetFilters() }
            }
        }
    }

    @ViewBuilder private var newEntries: some View {
        if dns.waiting > 0 {
            Button {
                showNewest()
            } label: {
                Label(tr("%lld new entries", count: dns.waiting), systemImage: "arrow.up").font(.callout.weight(.medium))
            }
            .buttonStyle(.borderedProminent).controlSize(.small).padding(.top, Theme.Spacing.pt30).transition(.panel(from: .top))
        }
    }

    private func showNewest() {
        dns.showNew()
        scrollToNewest += 1
    }
    /// The log goes back further than today when the page was open before, and then the day matters more than the second.
    static func timeText(_ time: Date) -> String {
        guard Calendar.current.isDateInToday(time) else { return time.formatted(date: .numeric, time: .shortened) }
        return time.formatted(.dateTime.hour().minute().second())
    }
    /// "Blocked by Analytics SDKs (*.google-analytics.com)": the list and rule, by name where they still exist.
    static func blockedText(_ e: DNSLogEntry, in repository: RuleRepository) -> String? {
        guard e.outcome == .blocked else { return nil }
        let group = e.groupID.flatMap { id in repository.groups.contains { $0.id == id } ? repository.groupName(id) : nil }
        let rule = e.ruleID.flatMap { repository.rule($0) }.map(RuleSummary.describe)
        return tr("Blocked by %@", [group, rule].compactMap { $0 }.joined(separator: ": ").nonEmptyOr(tr("a block rule")))
    }
    private func app(_ e: DNSLogEntry) -> String {
        var parts = [e.process.map(AppName.of) ?? "–"]
        if let u = e.userID, showUser || SystemAccounts.contains(u) { parts.append(CodeSignatureInfo.userName(u)) }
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
    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private extension String { func nonEmptyOr(_ other: String) -> String { isEmpty ? other : self } }
