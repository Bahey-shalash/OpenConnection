import SwiftUI
import PolicyCore

extension MonitorScreenModel {
    /// The row selected in a list that shows `held`, wherever it is in the tree.
    func selectedRow(of list: MonitorListState, held: [MonitorRow]?) -> MonitorRow? {
        list.selection == nil ? nil : list.selectedRow(in: MonitorListState.steady(rows, held: held))
    }
}

/// The left column of the Map page: search, notices, the connections and the traffic chart. Each part reads what it shows by itself, so a poll
/// that only changes the bars does not touch the list.
struct MonitorListPane: View {
    @Binding var state: MonitorPageState
    @Binding var held: [MonitorRow]?
    let pointerIsOver: (Bool) -> Void
    @Binding var why: MonitorConnection?
    let focus: FocusState<MonitorKeyboardFocus?>.Binding

    var body: some View {
        VStack(spacing: 0) {
            FilterBar(focus: focus)
            MonitorNotices()
            MonitorConnections(state: $state, held: $held, pointerIsOver: pointerIsOver, why: $why, focus: focus)
            FeedStatusLine()
            if state.showsChart {
                Divider()
                MonitorChartPanel(window: $state.chart).transition(.panel(from: .bottom))
            }
        }
        .clipped().focusSection()
    }
}

/// What stands between the search field and the list. A change of it is seen moving; the list itself never moves (see `MonitorConnections`).
private struct MonitorNotices: View {
    @Environment(MonitorScreenModel.self) private var monitor
    var body: some View {
        let isNarrowed = !monitor.narrowedBy.isEmpty
        VStack(spacing: 0) {
            if isNarrowed { MonitorNarrowedBar().transition(.card) }
            if let note = monitor.placeListNote { CutListNote(text: note).transition(.card) }
            if let problem = monitor.feed.statisticsProblem {
                Banner(text: problem, kind: .problem).padding(.horizontal, Theme.Spacing.pt12).padding(.bottom, Theme.Spacing.pt6).transition(.card)
            }
        }
        .motion(.standard, value: [isNarrowed, monitor.placeListIsCut, monitor.feed.statisticsProblem != nil])
    }
}

/// Only when something needs saying: the normal "Statistics from the policy service…" line was noise.
private struct FeedStatusLine: View {
    @Environment(MonitorScreenModel.self) private var monitor
    var body: some View {
        if !monitor.feed.statusIsRoutine {
            Text(monitor.feed.status).font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Spacing.pt12).padding(.vertical, Theme.Spacing.pt5).lineLimit(3).help(monitor.feed.status)
                .textSelection(.enabled)
        }
    }
}

/// The connections as a tree of apps, sites and servers, or a word where there are none.
private struct MonitorConnections: View {
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(MonitorActions.self) private var actions
    @Environment(SettingsStore.self) private var settingsStore
    @Binding var state: MonitorPageState
    @Binding var held: [MonitorRow]?
    let pointerIsOver: (Bool) -> Void
    @Binding var why: MonitorConnection?
    let focus: FocusState<MonitorKeyboardFocus?>.Binding
    /// The list is too narrow for a name and the small traffic bars: the bars go, since a name cut to "M…ces" says nothing.
    @State private var isNarrow = false
    private var bits: Bool { settingsStore.settings.controlCenter.rateUnit == .bits }

    var body: some View {
        if monitor.feed.hasData {
            let fresh = monitor.rows
            let rows = MonitorListState.steady(fresh, held: held)
            connections(rows)
                .overlay(alignment: .top) { waitingButton(fresh, behind: rows) }
                .onHover(perform: pointerIsOver)
                .onDisappear { pointerIsOver(false) }
        } else {
            nothingYet
        }
    }
    private var nothingYet: some View {
        ContentUnavailableView {
            Label("Nothing to show yet", systemImage: "clock")
        } description: {
            Text("Connections show up here as soon as OpenConnection runs. System shows what is missing.")
        } actions: {
            #if OPENCONNECTION_DEVELOPMENT
                Button("Show Example Data") { Task { await monitor.loadDemoHistory() } }
            #endif
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder private func waitingButton(_ fresh: [MonitorRow], behind rows: [MonitorRow]) -> some View {
        let count = held == nil ? 0 : state.list.waiting(fresh, behind: rows)
        if count > 0 {
            Button {
                held = monitor.rows
            } label: {
                Label(tr("%lld new entries", count: count), systemImage: "arrow.up").font(.callout.weight(.medium))
            }
            .buttonStyle(.borderedProminent).controlSize(.small).padding(.top, Theme.Spacing.pt6)
        }
    }

    private func connections(_ rows: [MonitorRow]) -> some View {
        let peak = rows.flatMap { $0.activitySent + $0.activityReceived }.max() ?? 0
        let hidden = monitor.feed.hiddenTraffic
        let items = state.list.items(rows, hasHidden: monitor.feed.hiddenConnections > 0 || hidden.sent + hidden.received > 0)
        return List(items, selection: $state.list.selection) { listItem($0, peak: peak) }
            .listStyle(.plain).accessibilityLabel("Connections").focused(focus, equals: .list)
            .onGeometryChange(for: Bool.self) {
                $0.size.width < WindowLayout.monitorListWithBars
            } action: {
                isNarrow = $0
            }
            .onKeyPress(.rightArrow) {
                state.list.stepIn(rows)
                return .handled
            }
            .onKeyPress(.leftArrow) {
                state.list.stepOut(rows)
                return .handled
            }
            .onExitCommand { monitor.goUp(&state.list, rows: rows) }
            // Rows keep their identity and height, and nothing animates while the list changes: animated rows were drawn on top of each other.
            .transaction { $0.animation = nil }
            .replaced(when: rows.isEmpty) {
                ContentUnavailableView {
                    Label("No matching connections", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("Change the time range or filters.")
                } actions: {
                    if monitor.canWiden { Button("Reset") { monitor.reset() } }
                }
            }
    }

    @ViewBuilder private func listItem(_ item: MonitorListState.Item, peak: UInt64) -> some View {
        switch item {
        case .row(let r, let depth):
            ConnectionListRow(
                row: r, depth: depth, expanded: state.list.expanded.contains(r.id), peak: peak, bits: bits,
                showsBars: !isNarrow,
                onMap: monitor.centre == .map && state.list.selection == r.id,
                given: actions.verdict(for: r),
                canDecide: !settingsStore.editingLocked,
                toggle: { state.list.toggle(r.id) },
                verdict: { actions.apply($0 ? .allow : .deny, to: r, for: .permanent) }
            )
            .equatable()
            .rowCarries { r.carried }
            .contextMenu { MonitorRowMenu(row: r) { why = $0 } }
        case .more(let parent, let count, let depth):
            Button {
                state.list.showAllChildren(of: parent)
            } label: {
                Text("\(count) more…").font(.callout).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).padding(.leading, CGFloat(depth) * ConnectionListRow.indent + Theme.Spacing.pt36).padding(.vertical, Theme.Spacing.pt2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .selectionDisabled()
        case .hidden:
            HiddenRow(
                connections: monitor.feed.hiddenConnections, sent: monitor.feed.hiddenTraffic.sent, received: monitor.feed.hiddenTraffic.received, bits: bits
            )
            .selectionDisabled()
        }
    }
}

/// How the list stays where it is and keeps up with the selection: held under the pointer, one level up on Escape.
struct ListKeeping: ViewModifier {
    @Environment(MonitorScreenModel.self) private var monitor
    let holding: Bool
    @Binding var held: [MonitorRow]?
    @Binding var state: MonitorPageState
    @Binding var why: MonitorConnection?

    /// What the list shows and in which order, apart from the connections themselves.
    private var arrangement: [String] {
        monitor.narrowedBy
            + [monitor.range.rawValue, monitor.sort.rawValue, monitor.hierarchy.rawValue, monitor.userScope.rawValue, "\(monitor.feed.hiddenConnections)"]
    }
    func body(content: Content) -> some View {
        let rows = MonitorListState.steady(monitor.rows, held: held)
        content
            .onExitCommand { monitor.goUp(&state.list, rows: rows) }
            .onChange(of: holding, initial: true) { _, holds in held = holds ? monitor.rows : nil }
            // A choice of what to list or how shows at once.
            .onChange(of: arrangement) { if holding { held = monitor.rows } }
            .onChange(of: state.list.pendingSelect) { _, _ in state.list.selectPending(in: monitor.rows) }
            .onChange(of: rows.first?.id, initial: true) { _, first in state.list.seedFirstRow(first) }
            // Screenshots and checks: start with the row of this name selected, its parents open, once the rows have arrived.
            .onChange(of: rows.count, initial: true) { _, _ in state.list.selectPending(in: rows) }
            .whySheet($why)
    }
}

/// The map counts every connection of the range, the list holds the newest ones: without a word the numbers seem to disagree.
private struct CutListNote: View {
    let text: String
    var body: some View {
        Text(verbatim: text).font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Theme.Spacing.pt12).padding(.bottom, Theme.Spacing.pt6)
    }
}
