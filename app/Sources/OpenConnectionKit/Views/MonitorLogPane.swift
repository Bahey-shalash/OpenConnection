import SwiftUI
import PolicyCore

/// Time, process, direction and server for each connection, newest at the top and grouped by day, limited to the selected row.
struct MonitorLogPane: View {
    @Environment(MonitorScreenModel.self) private var monitor
    let row: MonitorRow?
    /// From the connections of one row back to all of them.
    let showAll: () -> Void
    /// Escape: one level up.
    let goUp: () -> Void
    @State private var why: MonitorConnection?
    @State private var picked: Set<MonitorConnection.ID> = []
    /// Beside the inspector in a small window there is room for the time, the app and the site, and for nothing else.
    @State private var narrow = false

    var body: some View {
        let ids = row.map { Set($0.flowIDs) }
        let entries = monitor.logEntries(limitTo: ids)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                PaneHeader(
                    symbol: "list.bullet.rectangle", title: row.map { String(format: tr("Connections of %@"), $0.title) } ?? tr("All Connections"),
                    subtitle: monitor.logSubtitle(of: entries, limitTo: ids))
                if row != nil { Button("All Connections", action: showAll).buttonStyle(.link).fixedSize().padding(.trailing, Theme.Spacing.pt14) }
            }
            Divider()
            ScrollViewReader { proxy in
                List(selection: $picked) {
                    ForEach(MonitorLog.days(entries), id: \.day) { group in
                        Section {
                            ForEach(group.items) { c in
                                LogRow(connection: c, showUser: monitor.userScope == .all, narrow: narrow).id(c.id)
                                    .rowCarries { .site(c.displayHost) }
                            }
                        } header: {
                            Text(MonitorLog.dayTitle(group.day)).font(.headline).foregroundStyle(.primary)
                        }
                    }
                }
                .listStyle(.plain).accessibilityLabel("Connection Log")
                .contextMenu(forSelectionType: MonitorConnection.ID.self) { ids in
                    let chosen = entries.filter { ids.contains($0.id) }
                    if !chosen.isEmpty { menu(chosen) }
                }
                .onExitCommand { if picked.isEmpty { goUp() } else { picked = [] } }
                .onCopyCommand { Self.copied(picked, of: entries).map { [NSItemProvider(object: $0 as NSString)] } ?? [] }
                .replaced(when: entries.isEmpty) { Text("No connections to show.").font(.callout).foregroundStyle(.secondary) }
                .overlay(alignment: .bottomTrailing) {
                    if let first = entries.first {
                        Button {
                            Motion.run(.standard) { proxy.scrollTo(first.id, anchor: .top) }
                        } label: {
                            Image(systemName: "arrow.up.to.line").padding(Theme.Spacing.pt7).background(.regularMaterial, in: Circle())
                        }
                        .buttonStyle(.plain).help("Scroll to the newest entry").accessibilityLabel("Scroll to the newest entry").padding(Theme.Spacing.pt10)
                    }
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.4))
        .whySheet($why)
        .onGeometryChange(for: Bool.self) {
            $0.size.width < 430
        } action: {
            narrow = $0
        }
    }
    private func menu(_ chosen: [MonitorConnection]) -> some View {
        var seen = Set<String>()
        let targets = chosen.filter { seen.insert($0.processPath + "\u{1f}" + $0.displayHost).inserted }
            .map { SiteTarget(host: $0.displayHost, app: $0.processPath, ruleID: $0.ruleID) }
        return SiteMenu(targets, why: chosen.count == 1 ? { why = chosen[0] } : nil)
    }
    /// What Command-C copies: each place once, in the order of the list. Nil when a search hides every picked row or they left the log, so that
    /// the clipboard keeps what it has.
    static func copied(_ picked: Set<MonitorConnection.ID>, of entries: [MonitorConnection]) -> String? {
        var seen = Set<String>()
        let places = entries.filter { picked.contains($0.id) }.map(\.place).filter { seen.insert($0).inserted }
        return places.isEmpty ? nil : places.joined(separator: "\n")
    }
}

/// One entry of the connection log.
private struct LogRow: View {
    let connection: MonitorConnection
    let showUser: Bool
    let narrow: Bool
    var body: some View {
        let c = connection
        let tint: Color = c.outcome == .denied ? Theme.deny : c.direction == .incoming ? Theme.received : .primary
        HStack(spacing: narrow ? 4 : 8) {
            Text(c.lastSeen.formatted(date: .omitted, time: .standard)).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary).frame(
                minWidth: narrow ? nil : 64, alignment: .leading
            ).fixedSize()
            Text(c.processName).font(.system(.body, weight: .semibold)).lineLimit(1)
                .frame(width: 100, alignment: .leading).help(Text(verbatim: c.processPath))
            // In a narrow pane the app's name needs the room more than the account of a part of macOS.
            if let u = c.userID, showUser || (!narrow && SystemAccounts.contains(u)) {
                Text(verbatim: CodeSignatureInfo.userName(u)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Image(systemName: c.direction == .incoming ? "arrow.down.left" : "arrow.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityLabel(Text(c.direction == .incoming ? "Incoming" : "Outgoing"))
            Text(verbatim: narrow ? c.displayHost : c.place).lineLimit(1).truncationMode(.middle).layoutPriority(1).help(Text(verbatim: c.place))
            Spacer(minLength: narrow ? 0 : 4)
            if !narrow, let place = GeoMapModel.caption(for: c.location) {
                Text(place).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            if c.outcome == .denied {
                if narrow {
                    Image(systemName: "xmark.circle.fill").font(.caption).accessibilityLabel(Text("blocked"))
                } else {
                    PillBadge(text: tr("blocked"), tint: Theme.deny)
                }
            }
        }
        .foregroundStyle(tint).accessibilityElement(children: .combine)
    }
}
