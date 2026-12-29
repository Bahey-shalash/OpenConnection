import SwiftUI
import PolicyCore

/// Time, process, direction and server for each connection, newest at the top and grouped by day, limited to the selected row.
struct MonitorLogPane: View {
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(MonitorActions.self) private var actions
    @Environment(SettingsStore.self) private var settingsStore
    let row: MonitorRow?

    var body: some View {
        let entries = monitor.logEntries(limitTo: row.map { Set($0.flowIDs) })
        VStack(spacing: 0) {
            PaneHeader(
                symbol: "list.bullet.rectangle", title: row.map { String(format: tr("Connections of %@"), $0.title) } ?? tr("All Connections"),
                subtitle: String(format: tr("%d connections to %d sites"), entries.count, MonitorLog.domainCount(entries)))
            Divider()
            ScrollViewReader { proxy in
                List {
                    ForEach(MonitorLog.days(entries), id: \.day) { group in
                        Section {
                            ForEach(group.items) { c in
                                LogRow(connection: c, showUser: monitor.userScope == .all).id(c.id)
                                    .rowCarries(.site(c.displayHost))
                                    .contextMenu {
                                        Button("Copy Place") {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString("\(c.displayHost):\(c.remotePort.map(String.init) ?? "?")", forType: .string)
                                        }
                                        if c.outcome == .denied {
                                            Button("Allow for 5 Minutes") { actions.allowTemporarily(c) }.disabled(settingsStore.editingLocked)
                                        }
                                        Button("Block for Every App") { actions.blockForEveryApp([c.displayHost]) }.disabled(settingsStore.editingLocked)
                                    }
                            }
                        } header: {
                            Text(MonitorLog.dayTitle(group.day)).font(.headline).foregroundStyle(.primary)
                        }
                    }
                }
                .listStyle(.plain)
                .overlay { if entries.isEmpty { Text("No connections to show.").font(.callout).foregroundStyle(.secondary) } }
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
    }
}

/// One entry of the connection log.
private struct LogRow: View {
    let connection: MonitorConnection
    let showUser: Bool
    var body: some View {
        let c = connection
        let tint: Color = c.outcome == .denied ? Theme.deny : c.direction == .incoming ? Theme.received : .primary
        HStack(spacing: 8) {
            Text(c.lastSeen.formatted(date: .omitted, time: .standard)).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary).frame(
                width: 78, alignment: .leading)
            Text(c.processName).font(.system(.body, weight: .semibold)).lineLimit(1).frame(minWidth: 50, idealWidth: 110, maxWidth: 140, alignment: .leading)
            if showUser, let u = c.userID { Text("User \(u)").font(.caption2).foregroundStyle(.secondary) }
            Image(systemName: c.direction == .incoming ? "arrow.down.left" : "arrow.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text("\(c.displayHost):\(c.remotePort.map(String.init) ?? "?")").lineLimit(1).truncationMode(.middle).layoutPriority(1)
            Spacer(minLength: 4)
            if let place = GeoMapModel.caption(for: c.location) { Text(place).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail) }
            if c.outcome == .denied { PillBadge(text: tr("blocked"), tint: Theme.deny) }
        }
        .foregroundStyle(tint).accessibilityElement(children: .combine)
    }
}
