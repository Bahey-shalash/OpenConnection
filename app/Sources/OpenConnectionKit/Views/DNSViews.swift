import SwiftUI
import Charts
import PolicyWire
import PolicyCore

/// What the DNS proxy did in its last two minutes: a few numbers and what it blocked. Everything technical waits under Details.
struct DNSDashboardView: View {
    @Environment(DNSDashboardModel.self) private var dns
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(RuleRepository.self) private var repository
    @Environment(ChangeHistory.self) private var history
    @Environment(Navigator.self) private var navigator
    @Environment(ActivationModel.self) private var activation
    @State private var problem: String?

    private var proxyRuns: Bool { activation.state(.dnsProxy).isActive }
    var body: some View {
        @Bindable var dns = dns
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if dns.snapshot?.report != nil {
                    Text("What your apps looked up in the last 2 minutes.").font(.title3).foregroundStyle(.secondary)
                }
                if dns.stale { Banner(text: "The DNS proxy has not reported for a while. These numbers may be old.") }
                if dns.snapshot?.report == nil {
                    ContentUnavailableView {
                        Label("No DNS activity", systemImage: "network.badge.shield.half.filled")
                    } description: {
                        Text(verbatim: dns.snapshot == nil ? dns.status : SettingsText.noLookups(proxyRuns: proxyRuns))
                    } actions: {
                        if !proxyRuns { Button("Open System…") { navigator.open(.status()) } }
                    }
                    .frame(maxWidth: .infinity, minHeight: 240)
                } else {
                    summaryTiles
                    blockedCard
                    DisclosureGroup("Details", isExpanded: $dns.showsDetails.moving(.standard)) { details.padding(.top, Theme.Spacing.pt10) }
                }
                // The empty page says it already.
                if dns.snapshot != nil { Text(verbatim: dns.status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            }
            .motion(.standard, value: dns.stale).motion(.quick, value: dns.summary?.queryCount)
            .padding(Theme.Spacing.pt24).frame(maxWidth: Theme.Width.column).frame(maxWidth: .infinity)
        }
        .alive()
        .errorAlert($problem)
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
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(Theme.Spacing.pt12).frame(maxWidth: .infinity, alignment: .leading).background(
            Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
    }
    private func figure(_ title: LocalizedStringKey, _ value: String, tint: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(.title3.monospacedDigit().bold()).foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.7).contentTransition(.numericText())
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
        let top = dns.shownTopBlocked
        card("Blocked Sites") {
            if !settingsStore.settings.dns.dnsBlocking {
                Text("DNS blocking is off. Apps can still look up the sites on your lists, but connections to them are blocked.").font(.callout)
                    .foregroundStyle(
                        .secondary)
            } else if top.isEmpty {
                Text("Nothing has been blocked here yet.").font(.callout)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(top, id: \.name) { blockedRow($0.name, count: $0.count, ruleID: $0.ruleID) }
            }
            .onHover { dns.holdTop($0) }
            .onDisappear { dns.holdTop(false) }
            ValueRow("Block the sites on your lists in DNS as well") {
                Toggle("Block the sites on your lists in DNS as well", isOn: Bindable(settingsStore).settings.dns.dnsBlocking).toggleStyle(.switch)
                    .labelsHidden()
            }.padding(.top, Theme.Spacing.pt4)
        }
    }
    private func blockedRow(_ name: String, count: Int, ruleID: String?) -> some View {
        let access = repository.siteAccess(of: name, blockedBy: ruleID)
        let title = access == .ownRule ? tr("Show Rule") : access == .allowed ? tr("Allowed") : tr("Allow")
        return HStack(spacing: 8) {
            Image(systemName: access == .allowed ? "checkmark.circle.fill" : "hand.raised.fill")
                .foregroundStyle(access == .allowed ? Theme.allow : Theme.deny).contentTransition(.symbolEffect(.replace)).frame(width: 16)
                .accessibilityHidden(true)
            Text(verbatim: name).lineLimit(1).truncationMode(.middle).help(Text(verbatim: name))
            Spacer(minLength: 6)
            Text("\(count)×").font(.callout.monospacedDigit()).foregroundStyle(.secondary).contentTransition(.numericText())
            Button {
                if access == .ownRule { navigator.showRules(for: name) } else { allow(name) }
            } label: {
                MorphingText(title)
            }
            .controlSize(.small).disabled(access == .allowed || access != .ownRule && settingsStore.editingLocked)
            .motion(.word, value: title).named(title, for: name)
            .help(access == .ownRule ? "One of your rules blocks this site" : "Lets this site through your lists")
        }
        .carries(.site(name))
        .contextMenu {
            Button("Allow") { allow(name) }.disabled(access != .open && access != .blocked || settingsStore.editingLocked)
            Button("Copy Site") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(name, forType: .string)
            }
        }
    }
    private func allow(_ name: String) {
        do { try DNSSiteActions.allow([name], in: repository, history: history) } catch { problem = errorText(error) }
    }
    private var protocolChart: some View {
        card("How Lookups Were Sent") {
            countChart(dns.queriesByProtocol.map { (name: $0.name.uppercased(), count: $0.count) }, axis: "Protocol")
        }
    }
    private var routeChart: some View {
        card("Where Lookups Went") { countChart(dns.routes, axis: "Route") }
    }
    /// One bar for each name, with the name on the axis and the number at its end, so that nothing is told by colour.
    @ViewBuilder private func countChart(_ rows: [(name: String, count: Int)], axis: LocalizedStringKey) -> some View {
        if rows.isEmpty {
            Text("No lookups yet.").foregroundStyle(.secondary)
        } else {
            Chart(rows, id: \.name) { r in
                BarMark(x: .value("Lookups", r.count), y: .value(axis, r.name)).foregroundStyle(Color.accentColor)
                    .annotation(position: .trailing) { Text(verbatim: "\(r.count)").font(.caption.monospacedDigit()) }
                    .accessibilityLabel(Text(verbatim: r.name)).accessibilityValue(Text(verbatim: "\(r.count)"))
            }
            .chartYAxis { AxisMarks(preset: .aligned, position: .leading) { AxisValueLabel() } }  // beside the bars, never across them
            .chartXAxis(.hidden).chartLegend(.hidden).frame(height: max(80, CGFloat(rows.count) * 34))
        }
    }
    @ViewBuilder private var latencyCharts: some View {
        let cards = dns.cards.filter { $0.completed > 0 }
        if !cards.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                card("Speed of Each DNS Server") { speedChart(cards) }
                card("Results of Each DNS Server") { resultsChart(cards) }
            }
        }
    }
    /// The slowest bars are fainter than the average ones and each bar is named above it, so that they differ without colour.
    private func speedChart(_ cards: [DNSResolverCard]) -> some View {
        Chart {
            ForEach(cards) { c in
                if let a = c.averageMilliseconds { speedBar(c.title, a, .average) }
                if let m = c.maximumMilliseconds { speedBar(c.title, m, .slowest) }
            }
        }
        .chartForegroundStyleScale(domain: DNSSpeedSeries.allCases.map(\.title), range: DNSSpeedSeries.allCases.map { Color.accentColor.opacity($0.opacity) })
        .chartYAxisLabel("milliseconds").frame(height: 150)
    }
    private func speedBar(_ server: String, _ milliseconds: Double, _ series: DNSSpeedSeries) -> some ChartContent {
        BarMark(x: .value("DNS Server", server), y: .value("ms", milliseconds)).foregroundStyle(by: .value("Kind", series.title))
            .position(by: .value("Kind", series.title))
            .annotation(position: .top) { Text(verbatim: series.mark).font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true) }
            .accessibilityLabel(Text(verbatim: "\(server), \(series.title)")).accessibilityValue(Text(verbatim: Self.ms(milliseconds)))
    }
    private func resultsChart(_ cards: [DNSResolverCard]) -> some View {
        Chart {
            ForEach(cards) { c in
                resultBar(c.title, c.succeeded, .succeeded)
                resultBar(c.title, c.failed, .failed)
            }
        }
        .chartForegroundStyleScale(domain: DNSOutcomeSeries.allCases.map(\.title), range: [Theme.allow, Theme.deny]).frame(height: 150)
    }
    /// A tick inside the part that succeeded and a cross with the number above the part that failed say which is which without colour.
    private func resultBar(_ server: String, _ count: Int, _ series: DNSOutcomeSeries) -> some ChartContent {
        BarMark(x: .value("DNS Server", server), y: .value("Lookups", count)).foregroundStyle(by: .value("Outcome", series.title))
            .annotation(position: series == .failed ? .top : .overlay) {
                if count > 0 {
                    Label {
                        if series == .failed { Text(verbatim: "\(count)") }
                    } icon: {
                        Image(systemName: series.symbol)
                    }
                    .font(.caption2.weight(.bold)).foregroundStyle(series == .failed ? Color.primary : Color(nsColor: .textBackgroundColor))
                    .accessibilityHidden(true)
                }
            }
            .accessibilityLabel(Text(verbatim: "\(server), \(series.title)")).accessibilityValue(Text(verbatim: "\(count)"))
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
                Text(verbatim: c.title).accessibilityAddTraits(.isHeader).font(.headline).lineLimit(1).help(Text(verbatim: c.title))
                Spacer(minLength: 4)
                if let p = c.dnsProtocol { PillBadge(text: p.uppercased(), tint: Self.tint(c.kind)) }
            }
            Text(
                c.kind == .primary
                    ? "Answers all lookups."
                    : c.kind == .secondary
                        ? "Steps in when the first server fails or takes longer than 200 ms."
                        : "Answers your exceptions and the names of a VPN or company network, without encryption."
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
            if let e = c.endpoint { LabeledContent("Server", value: e).help(Text(verbatim: e)) }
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

/// The two bars of each server in the speed chart, told apart by strength and by a short name over the bar.
enum DNSSpeedSeries: CaseIterable {
    case average, slowest
    var title: String { self == .average ? tr("Average") : tr("Slowest") }
    var mark: String { self == .average ? tr("avg") : tr("max") }
    var opacity: Double { self == .average ? 1 : 0.4 }
}

/// The two parts of each server's bar of results, told apart by a symbol as well as by colour.
enum DNSOutcomeSeries: CaseIterable {
    case succeeded, failed
    var title: String { self == .succeeded ? tr("Succeeded") : tr("Failed") }
    var symbol: String { self == .succeeded ? "checkmark" : "xmark" }
}
