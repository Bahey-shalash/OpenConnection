import SwiftUI
import Charts
import PolicyWire
import PolicyCore

/// What the DNS proxy did in its last two minutes: a few numbers and what it blocked. Everything technical waits under Details.
struct DNSDashboardView: View {
    @Environment(DNSDashboardModel.self) private var dns
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(Simulation.self) private var simulation
    @Environment(QuickControls.self) private var controls
    @Environment(RuleRepository.self) private var repository
    @State private var showDetails = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("What your apps looked up in the last 2 minutes.").font(.title3).foregroundStyle(.secondary)
                if dns.stale { Banner(text: "The DNS proxy has not reported for a while. These numbers may be old.") }
                if dns.snapshot?.report == nil {
                    ContentUnavailableView {
                        Label("No DNS activity", systemImage: "network.badge.shield.half.filled")
                    } description: {
                        Text(dns.snapshot == nil ? dns.status : "Turn on encrypted DNS in Settings. Lookups then appear here.")
                    }
                    .frame(maxWidth: .infinity, minHeight: 240)
                } else {
                    summaryTiles
                    blockedCard
                    DisclosureGroup("Details", isExpanded: $showDetails) { details.padding(.top, Theme.Spacing.pt10) }
                }
                Text(dns.status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }.padding(Theme.Spacing.pt24).frame(maxWidth: 860).frame(maxWidth: .infinity)
        }
        .frame(minWidth: 640, minHeight: 520)
        .navigationTitle("DNS")
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await dns.refreshMetrics() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }.help("Refresh")
            }
        }
        .task { await dns.acquire() }
        .onDisappear { Task { await dns.release() } }
    }

    private func card<C: View>(_ title: LocalizedStringKey, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
        .padding(Theme.Spacing.pt12).frame(maxWidth: .infinity, alignment: .leading).background(
            Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
    }
    private func figure(_ title: LocalizedStringKey, _ value: String, tint: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(.title3.monospacedDigit().bold()).foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, Theme.Spacing.pt10).padding(.vertical, Theme.Spacing.pt7).frame(maxWidth: .infinity, alignment: .leading).background(
            Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner)
        )
        .accessibilityElement(children: .combine)
    }
    private static func ms(_ v: Double?) -> String { v.map { $0 < 10 ? String(format: "%.1f ms", $0) : String(format: "%.0f ms", $0) } ?? "–" }

    @ViewBuilder private var summaryTiles: some View {
        if let s = dns.summary {
            HStack(spacing: 10) {
                figure("Lookups", "\(s.queryCount)")
                figure("Blocked", "\(s.blockedCount ?? 0)", tint: (s.blockedCount ?? 0) > 0 ? Theme.deny : .primary)
                figure("Failed", "\(s.failureCount)", tint: s.failureCount > 0 ? Theme.deny : .primary)
                figure("Average time", Self.ms(s.averageResponseTime.map { $0 * 1000 }))
            }
        }
    }
    private var details: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let s = dns.summary {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], alignment: .leading, spacing: 8) {
                    figure("Answered", "\(s.answeredCount)")
                    figure("Backup server used", "\(dns.failovers)", tint: dns.failovers > 0 ? Theme.ask : .primary)
                    figure("Exceptions", "\(s.exceptionRouteCount)")
                    figure("Running", "\(s.runningCount)")
                    figure("Aborted", "\(s.abortionCount)")
                }
            }
            if !dns.cards.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 290), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                    ForEach(dns.cards) { resolverCard($0) }
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                protocolChart
                routeChart
            }
            latencyCharts
            timeChart
        }
    }
    /// Pi-hole's "top blocked domains": what the DNS proxy refused to resolve, with a way to let one through.
    @ViewBuilder private var blockedCard: some View {
        let top = dns.topBlocked
        card("Blocked Sites") {
            if !settingsStore.settings.dns.dnsBlocking {
                Text("DNS blocking is off. Apps can still look up the sites on your lists, but connections to them are blocked.").font(.callout)
                    .foregroundStyle(
                        .secondary)
            } else if top.isEmpty {
                Text("Nothing has been blocked here yet.").font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(top.prefix(10), id: \.name) { item in
                HStack(spacing: 8) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(Theme.deny)
                    Text(verbatim: item.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text("\(item.count)×").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Button("Allow") { allow(item.name) }.controlSize(.small).disabled(settingsStore.editingLocked)
                        .help("Allows this site for every app again")
                }
            }
            ValueRow("Block the sites on your lists in DNS as well") {
                Toggle("Block the sites on your lists in DNS as well", isOn: Bindable(settingsStore).settings.dns.dnsBlocking).toggleStyle(.switch)
                    .labelsHidden()
            }.padding(.top, Theme.Spacing.pt4)
        }
    }
    private func allow(_ name: String) {
        var r = Rule(id: UUID().uuidString, action: .allow, destination: Destination(.host, name))
        r.notes = tr("Allowed on the DNS page.")
        do {
            _ = try repository.add(r, approved: true)
            simulation.refresh()
        } catch { controls.notice = String(describing: error) }
    }
    private var protocolChart: some View {
        card("How Lookups Were Sent") {
            let rows = dns.queriesByProtocol
            if rows.isEmpty {
                Text("No lookups yet.").foregroundStyle(.secondary)
            } else {
                Chart(rows, id: \.name) { r in
                    BarMark(x: .value("Lookups", r.count), y: .value("Protocol", r.name.uppercased())).foregroundStyle(Color.accentColor).annotation(
                        position: .trailing
                    ) { Text(verbatim: "\(r.count)").font(.caption.monospacedDigit()) }
                }
                .chartXAxis(.hidden).chartLegend(.hidden).frame(height: max(80, CGFloat(rows.count) * 34))
            }
        }
    }
    private var routeChart: some View {
        card("Where Lookups Went") {
            let rows = dns.routes
            if rows.isEmpty {
                Text("No lookups yet.").foregroundStyle(.secondary)
            } else {
                Chart(rows, id: \.name) { r in
                    SectorMark(angle: .value("Lookups", r.count), innerRadius: .ratio(0.55)).foregroundStyle(by: .value("Route", r.name))
                }.frame(height: 120)
            }
        }
    }
    @ViewBuilder private var latencyCharts: some View {
        let cards = dns.cards.filter { $0.completed > 0 }
        if !cards.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                card("Speed of Each DNS Server") {
                    Chart {
                        ForEach(cards) { c in
                            if let a = c.averageMilliseconds {
                                BarMark(x: .value("DNS Server", c.title), y: .value("ms", a)).foregroundStyle(by: .value("Kind", "Average")).position(
                                    by: .value("Kind", "Average"))
                            }
                            if let m = c.maximumMilliseconds {
                                BarMark(x: .value("DNS Server", c.title), y: .value("ms", m)).foregroundStyle(by: .value("Kind", "Slowest")).position(
                                    by: .value("Kind", "Slowest"))
                            }
                        }
                    }.chartYAxisLabel("milliseconds").frame(height: 150)
                }
                card("Results of Each DNS Server") {
                    Chart {
                        ForEach(cards) { c in
                            BarMark(x: .value("DNS Server", c.title), y: .value("Lookups", c.succeeded)).foregroundStyle(by: .value("Outcome", "Succeeded"))
                            BarMark(x: .value("DNS Server", c.title), y: .value("Lookups", c.failed)).foregroundStyle(by: .value("Outcome", "Failed"))
                        }
                    }.chartForegroundStyleScale(["Succeeded": Theme.allow, "Failed": Theme.deny]).frame(height: 150)
                }
            }
        }
    }
    @ViewBuilder private var timeChart: some View {
        let points = dns.samples.filter { $0.averageMilliseconds != nil }
        if points.count > 1 {
            card("Average Response Time") {
                Chart(points) { p in
                    LineMark(x: .value("Time", p.date), y: .value("ms", p.averageMilliseconds ?? 0))
                    PointMark(x: .value("Time", p.date), y: .value("ms", p.averageMilliseconds ?? 0))
                }.frame(height: 120)
            }
        }
    }
    private func resolverCard(_ c: DNSResolverCard) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: Self.symbol(c.kind)).foregroundStyle(Self.tint(c.kind)).accessibilityHidden(true)
                Text(verbatim: c.title).font(.headline).lineLimit(1)
                Spacer(minLength: 4)
                if let p = c.dnsProtocol { PillBadge(text: p.uppercased(), tint: Self.tint(c.kind)) }
            }
            Text(
                c.kind == .primary
                    ? "Answers all lookups."
                    : c.kind == .secondary
                        ? "Steps in when the first server fails or takes longer than 200 ms."
                        : "Answers the domains you listed as exceptions, without encryption."
            ).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let rate = c.successRate {
                VStack(alignment: .leading, spacing: 3) {
                    GeometryReader { box in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.deny.opacity(c.failed > 0 ? 0.5 : 0.15))
                            Capsule().fill(Theme.allow).frame(width: box.size.width * rate)
                        }
                    }.frame(height: 6)
                    Text("\(Int((rate * 100).rounded())) % succeeded").font(.caption2).foregroundStyle(.secondary)
                }.accessibilityElement(children: .combine)
            }
            if let e = c.endpoint { LabeledContent("Server", value: e) }
            LabeledContent("Completed", value: "\(c.completed)")
            LabeledContent("Succeeded", value: c.successRate.map { "\(c.succeeded) (\(Int(($0 * 100).rounded())) %)" } ?? "\(c.succeeded)")
            LabeledContent("Failed", value: "\(c.failed)")
            LabeledContent("Average / slowest", value: "\(Self.ms(c.averageMilliseconds)) / \(Self.ms(c.maximumMilliseconds))")
            if c.kind == .secondary { LabeledContent("Used as failover", value: "\(c.failovers)") }
            if c.running > 0 || c.aborted > 0 { LabeledContent("Running / aborted", value: "\(c.running) / \(c.aborted)") }
            if let err = c.lastError {
                Label {
                    Text(err).lineLimit(3)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }.font(.caption).foregroundStyle(Theme.deny)
            }
        }
        .padding(Theme.Spacing.pt12).frame(maxWidth: .infinity, alignment: .leading).background(
            Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
    }
    private static func symbol(_ k: DNSResolverCard.Kind) -> String {
        switch k {
        case .primary: "1.circle.fill"
        case .secondary: "arrow.triangle.branch"
        case .exception: "exclamationmark.shield.fill"
        }
    }
    private static func tint(_ k: DNSResolverCard.Kind) -> Color {
        switch k {
        case .primary: .teal
        case .secondary: Theme.ask
        case .exception: Theme.sent
        }
    }
}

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
                    }.width(70)
                    TableColumn("Delta") { r in
                        let e = r.entry
                        Text(delta(e, in: entries)).monospacedDigit().foregroundStyle(.secondary)
                    }.width(60)
                    TableColumn("Request") { r in
                        let e = r.entry
                        Text("\(e.name) \(e.queryType)").lineLimit(1).help(e.name)
                    }.width(min: 160, ideal: 240)
                    TableColumn("DNS Server") { r in
                        let e = r.entry
                        Text(e.resolver ?? "–").lineLimit(1)
                    }.width(min: 90, ideal: 130)
                    TableColumn("Protocol") { r in
                        let e = r.entry
                        Text(e.dnsProtocol?.rawValue.uppercased() ?? "–")
                    }.width(70)
                    TableColumn("Connection") { r in
                        let e = r.entry
                        Text(connection(e)).lineLimit(1)
                    }.width(min: 80, ideal: 130)
                    TableColumn("Status") { r in
                        let e = r.entry
                        let blocked = e.outcome == .blocked
                        Label {
                            Text(status(e)).lineLimit(1)
                        } icon: {
                            Image(systemName: blocked ? "hand.raised.fill" : e.outcome.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(blocked || e.outcome.isError ? Theme.deny : Theme.allow)
                        }
                        .foregroundStyle(blocked || e.outcome.isError ? Theme.deny : .primary).help(status(e))
                    }.width(min: 120, ideal: 160)
                    TableColumn("Message") { r in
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
    private func delta(_ e: DNSLogEntry, in entries: [DNSLogEntry]) -> String {
        guard let i = entries.firstIndex(where: { $0.sequence == e.sequence }), i > 0 else { return "" }
        let d = e.time.timeIntervalSince(entries[i - 1].time)
        return d < 1 ? String(format: "+%.0f ms", d * 1000) : String(format: "+%.1f s", d)
    }
    private func connection(_ e: DNSLogEntry) -> String {
        var parts = [e.process.map { ($0 as NSString).lastPathComponent }, e.route.rawValue]
        if showUser, let u = e.userID { parts.append(tr("User %lld", Int(u))) }
        return parts.compactMap { $0 }.joined(separator: " · ")
    }
    private func status(_ e: DNSLogEntry) -> String {
        var t = e.outcome.rawValue
        if let ms = e.latencyMilliseconds { t += String(format: " %.0f ms", ms) }
        if e.usedSecondary { t += " ↻" }
        return t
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

private struct DNSLogRow: Identifiable {
    let entry: DNSLogEntry
    var id: UInt64 { entry.sequence }
}

private extension String { func nonEmptyOr(_ other: String) -> String { isEmpty ? other : self } }
