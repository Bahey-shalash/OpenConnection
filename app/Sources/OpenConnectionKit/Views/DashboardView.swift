import SwiftUI

/// Control Center widgets: small and large tiles in two columns, paged, with an edit mode (entered from the footer).
/// Tiles follow the vendor panel: a symbol tile on the left, title and value right-aligned (spec section 3.1, item 7).
struct DashboardView: View {
    @Environment(Navigator.self) private var navigator
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(DNSDashboardModel.self) private var dns
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(RuleRepository.self) private var repository
    @Binding var editing: Bool
    @State private var page = 0
    private var widgets: [DashboardWidget] { settingsStore.settings.controlCenter.widgets }
    private var bits: Bool { settingsStore.settings.controlCenter.rateUnit == .bits }
    private func set(_ new: [DashboardWidget]) { settingsStore.settings.controlCenter.widgets = new }

    var body: some View {
        let pages = DashboardLayout.pages(widgets)
        let current = min(page, max(pages.count - 1, 0))
        VStack(alignment: .leading, spacing: 8) {
            if editing { editBar }
            if pages.first?.isEmpty != false {
                Text("No widgets. Use Edit Widgets to add some.").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                grid(pages[current])
                if pages.count > 1 { pager(count: pages.count, current: current) }
            }
        }
    }

    private var editBar: some View {
        HStack {
            Text("Widgets").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Spacer()
            if !missing.isEmpty {
                Menu("Add Widget") { ForEach(missing) { k in Button(k.title) { set(DashboardLayout.add(k, to: widgets)) } } }.fixedSize().font(.caption)
            }
            Button("Done") { editing = false }.buttonStyle(.borderedProminent).controlSize(.small)
        }
    }
    private var missing: [WidgetKind] { WidgetKind.allCases.filter { k in !widgets.contains { $0.kind == k } } }

    private func pager(count: Int, current: Int) -> some View {
        HStack(spacing: 8) {
            Button {
                page = max(0, current - 1)
            } label: {
                Image(systemName: "chevron.left")
            }.buttonStyle(.borderless).disabled(current == 0).accessibilityLabel(Text("Previous page"))
            ForEach(0..<count, id: \.self) { i in
                Button {
                    page = i
                } label: {
                    Circle().fill(i == current ? Color.accentColor : Color.secondary.opacity(0.3)).frame(width: 7, height: 7)
                }
                .buttonStyle(.plain).help(Text("Page \(i + 1)")).accessibilityLabel(Text("Page \(i + 1)"))
            }
            Button {
                page = min(count - 1, current + 1)
            } label: {
                Image(systemName: "chevron.right")
            }.buttonStyle(.borderless).disabled(current >= count - 1).accessibilityLabel(Text("Next page"))
        }.frame(maxWidth: .infinity)
    }

    /// Two columns: a large tile fills a whole row, small tiles pair up.
    private static func rows(_ items: [DashboardWidget]) -> [[DashboardWidget]] {
        var rows: [[DashboardWidget]] = []
        var open: [DashboardWidget] = []
        for w in items {
            if w.size == .large {
                if !open.isEmpty {
                    rows.append(open)
                    open = []
                }
                rows.append([w])
            } else {
                open.append(w)
                if open.count == 2 {
                    rows.append(open)
                    open = []
                }
            }
        }
        if !open.isEmpty { rows.append(open) }
        return rows
    }
    private func grid(_ items: [DashboardWidget]) -> some View {
        VStack(spacing: 6) {
            ForEach(Array(Self.rows(items).enumerated()), id: \.offset) { _, row in
                HStack(spacing: 6) {
                    ForEach(row) { w in tile(w) }
                    if row.count == 1 && row[0].size == .small { Color.clear.frame(maxWidth: .infinity) }
                }
            }
        }
    }

    // MARK: tiles

    private func tile(_ w: DashboardWidget) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                ZStack(alignment: .topLeading) {
                    Image(systemName: w.kind.symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(width: 28, height: 28).background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 7))
                    if editing {
                        Button {
                            set(DashboardLayout.remove(w.kind, from: widgets))
                        } label: {
                            Image(systemName: "minus.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, Theme.deny)
                        }
                        .buttonStyle(.plain).offset(x: -5, y: -5).help(Text("Remove Widget")).accessibilityLabel(
                            Text(verbatim: String(localized: "Remove Widget: \(w.kind.title)")))
                    }
                }
                VStack(alignment: .trailing, spacing: 1) {
                    Text(verbatim: w.kind.title).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                    content(w)
                }.frame(maxWidth: .infinity, alignment: .trailing)
            }
            if editing { editControls(w) }
        }
        .padding(8).frame(maxWidth: .infinity, minHeight: 52, alignment: .topLeading)
        .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
        .overlay {
            if editing {
                RoundedRectangle(cornerRadius: Theme.cardCorner).strokeBorder(Color.accentColor.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .help(Text(verbatim: w.kind.details))
        .accessibilityElement(children: .contain)
        .contextMenu {
            Button("Show in Network Monitor") { navigator.open(.monitor) }
            Button("Show Rules") {
                navigator.open(.rules(w.kind == .blocked ? .all : .denied))
            }
            if w.kind == .dnsEncryption || w.kind == .dnsLookups {
                Button("DNS Encryption Settings…") {
                    navigator.showSettings(.dns)
                }
            }
        }
    }

    private func editControls(_ w: DashboardWidget) -> some View {
        HStack(spacing: 6) {
            Picker("Size", selection: Binding(get: { w.size }, set: { set(DashboardLayout.resize(w.kind, to: $0, in: widgets)) })) {
                Text("Small").tag(WidgetSize.small)
                Text("Large").tag(WidgetSize.large)
            }.pickerStyle(.segmented).labelsHidden().controlSize(.mini)
            Button {
                set(DashboardLayout.move(w.kind, by: -1, in: widgets))
            } label: {
                Image(systemName: "arrow.left")
            }.buttonStyle(.borderless).help(Text("Move Earlier")).accessibilityLabel(Text("Move Earlier"))
            Button {
                set(DashboardLayout.move(w.kind, by: 1, in: widgets))
            } label: {
                Image(systemName: "arrow.right")
            }.buttonStyle(.borderless).help(Text("Move Later")).accessibilityLabel(Text("Move Later"))
        }
    }

    private func value(_ s: String, _ tint: Color = .primary) -> some View {
        Text(verbatim: s).font(.callout.monospacedDigit().weight(.bold)).foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.7)
    }
    private func arrow(_ up: Bool, _ bytes: UInt64, suffix: String = "") -> some View {
        HStack(spacing: 3) {
            Text(verbatim: ByteFormat.string(bytes, bits: bits) + suffix).monospacedDigit()
            Image(systemName: up ? "arrow.up" : "arrow.down").font(.caption2.weight(.bold)).foregroundStyle(up ? Theme.sent : Theme.received)
        }.font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
    }

    @ViewBuilder private func content(_ w: DashboardWidget) -> some View {
        let d = monitor.feed.daily
        switch w.kind {
        case .trafficVolume:
            value(ByteFormat.string(d.sent + d.received, bits: bits))
            if w.size == .large {
                HStack(spacing: 12) {
                    arrow(true, d.sent)
                    arrow(false, d.received)
                }
            }
        case .sent: arrow(true, d.sent)
        case .received: arrow(false, d.received)
        case .trafficRate:
            let last = monitor.feed.recent.last
            arrow(true, last?.sent ?? 0, suffix: "/s")
            arrow(false, last?.received ?? 0, suffix: "/s")
        case .denied: value("\(d.denied) ×", d.denied > 0 ? Theme.deny : .primary)
        case .blocked: value("\(d.blocked) ×")
        case .dnsLookups: DNSLookupsWidgetContent(dns: dns, large: w.size == .large)
        case .dnsEncryption:
            let on = settingsStore.settings.dns.isEncrypting(activeProfileID: repository.activeProfileID)
            Text(on ? tr("On") : tr("Off")).font(.callout.weight(.bold)).foregroundStyle(on ? Theme.allow : .secondary)
        }
    }
}

/// What the DNS Lookups widget shows: the query count of the DNS proxy's latest report (BUG-ACT-07).
enum DNSLookupsFigure {
    /// The count to show, or nil while the proxy has not reported one.
    static func text(queryCount: Int?) -> String? { queryCount.map { $0.formatted() } }
}

private struct DNSLookupsWidgetContent: View {
    let dns: DNSDashboardModel
    let large: Bool
    var body: some View {
        // The count comes from the DNS proxy's report, which the model reads only while something shows it.
        Group {
            if let text = DNSLookupsFigure.text(queryCount: dns.summary?.queryCount) {
                Text(verbatim: text).font(.callout.monospacedDigit().weight(.bold)).lineLimit(1).minimumScaleFactor(0.7)
                if large {
                    Text("Lookups in the DNS proxy's latest report.").font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Not available").font(.callout).foregroundStyle(.secondary)
                if large {
                    Text("The DNS proxy has not reported lookup counts yet.").font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .task { await dns.acquire() }
        .onDisappear { Task { await dns.release() } }
    }
}
