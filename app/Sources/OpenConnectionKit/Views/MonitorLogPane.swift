import SwiftUI
import PolicyCore

/// Time, process, direction and server for each connection, newest at the top and grouped by day, limited to the selected row.
struct MonitorLogPane: View {
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(MonitorActions.self) private var actions
    @Environment(SettingsStore.self) private var settingsStore
    let row: MonitorRow?
    @State private var picked: Set<MonitorConnection.ID> = []
    /// Beside the inspector in a small window there is room for the time, the app and the site, and for nothing else.
    @State private var narrow = false

    var body: some View {
        let entries = monitor.logEntries(limitTo: row.map { Set($0.flowIDs) })
        VStack(spacing: 0) {
            PaneHeader(
                symbol: "list.bullet.rectangle", title: row.map { String(format: tr("Connections of %@"), $0.title) } ?? tr("All Connections"),
                subtitle: tr("%lld connections to %@", count: entries.count, tr("%lld sites", count: MonitorLog.domainCount(entries))))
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
                .onCopyCommand { picked.isEmpty ? [] : [NSItemProvider(object: Self.places(entries.filter { picked.contains($0.id) }) as NSString)] }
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
        .onGeometryChange(for: Bool.self) {
            $0.size.width < 430
        } action: {
            narrow = $0
        }
    }
    @ViewBuilder private func menu(_ chosen: [MonitorConnection]) -> some View {
        Button("Copy Place") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(Self.places(chosen), forType: .string)
        }
        if chosen.count == 1, chosen[0].outcome == .denied {
            Button("Allow for 5 Minutes") { actions.allowTemporarily(chosen[0]) }.disabled(settingsStore.editingLocked)
        }
        Button("Block for Every App") { actions.blockForEveryApp(Self.sites(chosen)) }.disabled(settingsStore.editingLocked)
    }
    /// Each once, in the order of the list.
    private static func sites(_ chosen: [MonitorConnection]) -> [String] {
        var seen = Set<String>()
        return chosen.map(\.displayHost).filter { seen.insert($0).inserted }
    }
    private static func places(_ chosen: [MonitorConnection]) -> String {
        var seen = Set<String>()
        return chosen.map(\.place).filter { seen.insert($0).inserted }.joined(separator: "\n")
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
                .frame(width: narrow ? 58 : 100, alignment: .leading)
            if let u = c.userID, showUser || SystemAccounts.contains(u) {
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
