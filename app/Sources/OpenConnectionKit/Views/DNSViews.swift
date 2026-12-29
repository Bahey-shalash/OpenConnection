import SwiftUI
import Charts
import PolicyWire
import PolicyCore

/// "DNS Encryption Dashboard": what the DNS proxy did in its last two minutes.
struct DNSDashboardView: View {
    @Environment(DNSDashboardModel.self) private var dns
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(Simulation.self) private var simulation
    @Environment(QuickControls.self) private var controls
    @Environment(RuleRepository.self) private var repository

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Activity of the last 2 minutes.").font(.callout).foregroundStyle(.secondary)
                if dns.stale { Banner(text: "No report from the DNS proxy for a while") }
                if dns.snapshot?.report == nil {
                    ContentUnavailableView {
                        Label("No DNS activity", systemImage: "network.badge.shield.half.filled")
                    } description: {
                        Text(dns.snapshot == nil ? dns.status : "The DNS proxy has not reported yet. Turn on encrypted DNS in Settings and make some lookups.")
                    }
                    .frame(maxWidth: .infinity, minHeight: 240)
                } else {
                    summaryCard
                    blockedCard
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                        protocolChart
                        routeChart
                    }
                    latencyCharts
                    if !dns.cards.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 290), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                            ForEach(dns.cards) { resolverCard($0) }
                        }
                    }
                    timeChart
                }
                Text(dns.status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }.padding(Theme.Spacing.pt18)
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
            Color(nsColor: .controlBackgroundColor).opacity(0.7), in: RoundedRectangle(cornerRadius: Theme.Radius.pt8)
        )
        .accessibilityElement(children: .combine)
    }
    private static func ms(_ v: Double?) -> String { v.map { $0 < 10 ? String(format: "%.1f ms", $0) : String(format: "%.0f ms", $0) } ?? "–" }

    @ViewBuilder private var summaryCard: some View {
        if let s = dns.summary {
            card("System Summary") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], alignment: .leading, spacing: 8) {
                    figure("Queries", "\(s.queryCount)")
                    figure("Answered", "\(s.answeredCount)")
                    figure("Blocked", "\(s.blockedCount ?? 0)", tint: (s.blockedCount ?? 0) > 0 ? Theme.deny : .primary)
                    figure("Failed", "\(s.failureCount)", tint: s.failureCount > 0 ? Theme.deny : .primary)
                    figure("Average latency", Self.ms(s.averageResponseTime.map { $0 * 1000 }))
                    figure("Failovers", "\(dns.failovers)", tint: dns.failovers > 0 ? Theme.ask : .primary)
                    figure("Exception hits", "\(s.exceptionRouteCount)")
                    figure("Running", "\(s.runningCount)")
                    figure("Aborted", "\(s.abortionCount)")
                }
                Text("There is no DNS cache in the proxy, so there are no cache hits. Exception hits count lookups that matched a configured exception.").font(
                    .caption2
                ).foregroundStyle(.secondary)
            }
        }
    }
    /// Pi-hole's "top blocked domains": what the DNS proxy refused to resolve, with a way to let one through.
    @ViewBuilder private var blockedCard: some View {
        let top = dns.topBlocked
        card("Blocked Names") {
            if !settingsStore.settings.dns.dnsBlocking {
                Text("DNS blocking is off. Names on blocklists still resolve and only their connections are blocked.").font(.callout).foregroundStyle(
                    .secondary)
            } else if top.isEmpty {
                Text("Nothing blocked in the log read so far. Names on active blocklists and domain block rules are answered with 0.0.0.0 here.").font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(top.prefix(10), id: \.name) { item in
                HStack(spacing: 8) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(Theme.deny)
                    Text(verbatim: item.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text("\(item.count)×").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Button("Allow") { allow(item.name) }.controlSize(.small).disabled(settingsStore.editingLocked)
                        .help("Adds a rule that allows this name for every program, so it resolves again")
                }
            }
            Toggle("Block names on blocklists in DNS", isOn: Bindable(settingsStore).settings.dns.dnsBlocking).toggleStyle(.switch).padding(
                .top, Theme.Spacing.pt4)
        }
    }
    private func allow(_ name: String) {
        var r = Rule(id: UUID().uuidString, action: .allow, destination: Destination(.host, name))
        r.notes = tr("Allowed from the DNS dashboard.")
        do {
            _ = try repository.add(r, approved: true)
            simulation.refresh()
        } catch { controls.notice = String(describing: error) }
    }
    private var protocolChart: some View {
        card("Queries per Protocol") {
            let rows = dns.queriesByProtocol
            if rows.isEmpty {
                Text("No queries yet.").foregroundStyle(.secondary)
            } else {
                Chart(rows, id: \.name) { r in
                    BarMark(x: .value("Queries", r.count), y: .value("Protocol", r.name)).foregroundStyle(by: .value("Protocol", r.name)).annotation(
                        position: .trailing
                    ) { Text("\(r.count)").font(.caption2) }
                }
                .chartLegend(.hidden).frame(height: max(80, CGFloat(rows.count) * 34))
            }
        }
    }
    private var routeChart: some View {
        card("Queries per Route") {
            let rows = dns.routes
            if rows.isEmpty {
                Text("No queries yet.").foregroundStyle(.secondary)
            } else {
                Chart(rows, id: \.name) { r in
                    SectorMark(angle: .value("Queries", r.count), innerRadius: .ratio(0.55)).foregroundStyle(by: .value("Route", r.name))
                }.frame(height: 120)
            }
        }
    }
    @ViewBuilder private var latencyCharts: some View {
        let cards = dns.cards.filter { $0.completed > 0 }
        if !cards.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                card("Latency per Resolver") {
                    Chart {
                        ForEach(cards) { c in
                            if let a = c.averageMilliseconds {
                                BarMark(x: .value("Resolver", c.title), y: .value("ms", a)).foregroundStyle(by: .value("Kind", "Average")).position(
                                    by: .value("Kind", "Average"))
                            }
                            if let m = c.maximumMilliseconds {
                                BarMark(x: .value("Resolver", c.title), y: .value("ms", m)).foregroundStyle(by: .value("Kind", "Slowest")).position(
                                    by: .value("Kind", "Slowest"))
                            }
                        }
                    }.chartYAxisLabel("milliseconds").frame(height: 150)
                }
                card("Outcomes per Resolver") {
                    Chart {
                        ForEach(cards) { c in
                            BarMark(x: .value("Resolver", c.title), y: .value("Queries", c.succeeded)).foregroundStyle(by: .value("Outcome", "Succeeded"))
                            BarMark(x: .value("Resolver", c.title), y: .value("Queries", c.failed)).foregroundStyle(by: .value("Outcome", "Failed"))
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
                    ? "Answers every lookup unless an exception applies."
                    : c.kind == .secondary
                        ? "The backup, asked when the first one is slow or down." : "Answers plain lookups for your exceptions."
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
                Image(systemName: "list.bullet.rectangle").font(.system(size: Theme.FontSize.pt22)).foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text("DNS Encryption Log").font(.title3.weight(.semibold))
                    Text("\(entries.count) of \(dns.entries.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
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
                    TableColumn("Resolver") { r in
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
        .searchable(text: Bindable(dns).filterText, prompt: Text("Filter by name, process or resolver"))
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
        if showUser, let u = e.userID { parts.append(tr("uid %lld", Int(u))) }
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
