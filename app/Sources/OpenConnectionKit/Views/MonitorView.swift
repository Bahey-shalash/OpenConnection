import SwiftUI
import Charts
import PolicyWire
import PolicyCore

/// The Network Monitor. Layout follows the reference: three columns. Left: search, the connection list and the traffic chart under it.
/// Middle: the world map or, instead of it, the connection log (never both). Right: the inspector. All of them switch on and off from the title bar.
public struct MonitorWindowView: View {
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(MonitorActions.self) private var actions
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(TemporaryVerdicts.self) private var verdicts
    @Environment(Navigator.self) private var navigator
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var focus: MonitorKeyboardFocus?
    /// Unknown until the map was measured once. Until then the inspector waits, or it would slide in and out again as the page opens.
    @State private var mapIsWide: Bool?
    /// The list is too narrow for a name and the small traffic bars: the bars go, since a name cut to "M…ces" says nothing.
    @State private var listIsNarrow = false
    @State private var pageWidth: CGFloat = 0
    /// Wider for a moment when the map takes the middle, see `giveListItsWidthBack`.
    @State private var listMinimum = WindowLayout.monitorList
    /// The rows as they stood when the pointer came to the list or a row was picked, so that nothing moves under the hand.
    @State private var held: [MonitorRow]?
    @State private var pointerOnList = false
    @State private var why: MonitorConnection?
    @State private var showsFilterOptions = false
    private var bits: Bool { settingsStore.settings.controlCenter.rateUnit == .bits }

    /// Shown as the main window's Activity section rather than in its own window.
    var embedded = false
    public init(embedded: Bool = false) { self.embedded = embedded }

    private var centre: MonitorCentre { monitor.centre }
    /// What is open and selected here. The model keeps it, so leaving the page and coming back changes nothing.
    private var state: Binding<MonitorPageState> { embedded ? Bindable(monitor).page : Bindable(monitor).window }
    private var list: MonitorListState { state.wrappedValue.list }
    private var showInspector: Bool {
        state.wrappedValue.inspectorChoice ?? (centre != .map || mapIsWide == true || list.selection != nil || !monitor.geo.selection.isEmpty)
    }

    public var body: some View {
        let fresh = monitor.rows
        let rows = MonitorListState.steady(fresh, held: held)
        let selected = list.selectedRow(in: rows)
        let holding = pointerOnList || list.selection != nil
        // With the map, the inspector floats over it as a glass panel, as in the reference, and the map frames places in the
        // part left uncovered. With the log, or nothing in the middle, it is an ordinary third column.
        HSplitView {
            if centre == .none {
                listPane(rows, fresh: fresh, selected: selected).frame(minWidth: WindowLayout.monitorList, maxWidth: .infinity, maxHeight: .infinity)
            } else {
                listPane(rows, fresh: fresh, selected: selected).frame(
                    minWidth: listMinimum, idealWidth: WindowLayout.monitorListIdeal, maxWidth: 520, maxHeight: .infinity)
                centrePane(selected).frame(
                    minWidth: centre == .map ? WindowLayout.monitorMap : WindowLayout.monitorLog, idealWidth: 900, maxWidth: .infinity,
                    maxHeight: .infinity)
            }
            if showInspector, centre != .map {
                inspector(selected).frame(minWidth: WindowLayout.monitorInspector, idealWidth: 330, maxWidth: 460, maxHeight: .infinity)
                    .background(.background.secondary)
            }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            pageWidth = $0
        }
        .modifier(ListKeeping(rows: rows, holding: holding, held: $held, state: state, why: $why, arrangement: arrangement, goUp: { goUp(rows) }))
        .onChange(of: centre) { old, new in if old == .log, new == .map { giveListItsWidthBack() } }
        .alive().navigationTitle(tr("Map")).focusedSceneValue(\.mapIsPage, embedded)
        .background {
            if !embedded { WindowLevelSetter(floating: settingsStore.settings.monitor.floatOnTop) }
        }
        .toolbar { toolbarContent }
        // The map is dark in both appearances. Without this the toolbar over it took its colours from the map: dark pills in a light window.
        .toolbarColorScheme(colorScheme, for: .windowToolbar).toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .errorAlert(Binding(get: { verdicts.lastError }, set: { if $0 == nil { verdicts.lastError = nil } }))
        .confirmationDialog(
            "Remove identifying details?", isPresented: Binding(get: { monitor.pendingHide != nil }, set: { if !$0 { monitor.pendingHide = nil } }),
            titleVisibility: .visible
        ) {
            Button("Hide \(monitor.pendingHide?.flowIDs.count ?? 0) connections", role: .destructive) {
                if let r = monitor.pendingHide { Task { await monitor.hide(r) } }
            }
            Button("Cancel", role: .cancel) { monitor.pendingHide = nil }
        } message: {
            Text(
                """
                The totals stay, but the app, the sites and the single connections are forgotten. Older backups may still contain them.
                """
            )
        }
        .onChange(of: rows.first?.id, initial: true) { _, first in state.wrappedValue.list.seedFirstRow(first) }
        .onChange(of: monitor.range) { _, _ in
            state.wrappedValue.chart.reset()
            Task { await monitor.refresh() }
        }
        .onChange(of: monitor.geo.selection) { _, places in
            state.wrappedValue.list.placesPicked(places, rows: monitor.rows)
            // The map keeps no keys, so after a click on it Escape would lead nowhere.
            if focus != .search { focus = .list }
        }
        .task {
            if let name = DevelopmentSwitches.current["OPENCONNECTION_MONITOR_SELECT"], list.selection == nil {
                state.wrappedValue.list.selectWhenThere(name)
            }
            monitor.prepareForOpen(switches: .current)
            await monitor.refresh()
        }
        // Screenshots and checks: start with the row of this name selected, its parents open, once the rows have arrived.
        .onChange(of: rows.count, initial: true) { _, _ in state.wrappedValue.list.selectPending(in: rows) }
        .frame(minWidth: WindowLayout.monitor, idealWidth: 1300, minHeight: 560, idealHeight: 800)
        .whileSeen({ monitor.feed.watch() }, stop: { monitor.feed.unwatch() })
    }

    /// What the list shows and in which order, apart from the connections themselves.
    private var arrangement: [String] {
        monitor.narrowedBy
            + [monitor.range.rawValue, monitor.sort.rawValue, monitor.hierarchy.rawValue, monitor.userScope.rawValue, "\(monitor.feed.hiddenConnections)"]
    }
    private func goUp(_ rows: [MonitorRow]) { monitor.goUp(&state.wrappedValue.list, rows: rows) }

    /// The log and the inspector beside it squeeze the list. The split view does not widen it again when they leave, so the map got the room and
    /// the list kept too little for its names. The minimum is raised for one layout and then let go, so the divider can still be dragged.
    private func giveListItsWidthBack() {
        guard WindowLayout.listHasRoomBesideMap(in: pageWidth) else { return }
        listMinimum = WindowLayout.monitorListIdeal
        Task {
            try? await monitor.feed.clock.sleep(for: 0.1)
            listMinimum = WindowLayout.monitorList
        }
    }

    // MARK: toolbar

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            Button {
                showsFilterOptions.toggle()
            } label: {
                Label("Filter Options", systemImage: "slider.horizontal.3")
            }
            .popover(isPresented: $showsFilterOptions, arrowEdge: .bottom) { MonitorFilterOptions() }
            .help("Group, sort and filter the connection list").accessibilityLabel("Filter Options")
            Toggle(isOn: state.showsChart.moving(.standard)) { Label("Traffic Chart", systemImage: "chart.bar") }.toggleStyle(.button)
                .help("Show or hide the traffic chart under the list").accessibilityLabel("Traffic Chart")
            Toggle(isOn: Binding(get: { centre == .log }, set: { monitor.setLogShown($0) })) { Label("Connection Log", systemImage: "list.bullet.rectangle") }
                .toggleStyle(.button).help("Show the connection log instead of the map").accessibilityLabel(
                    "Connection Log")
            Toggle(isOn: Binding(get: { centre == .map }, set: { monitor.setMapShown($0) })) { Label("Map", systemImage: "map") }
                .toggleStyle(.button).help("Show where connections went instead of the log").accessibilityLabel(
                    "World Map")
            Toggle(isOn: Binding(get: { showInspector }, set: { state.wrappedValue.inspectorChoice = $0 }).moving(.standard)) {
                Label("Inspector", systemImage: "sidebar.right")
            }
            .toggleStyle(.button).keyboardShortcut("i", modifiers: .command)
            .help("Show or hide the inspector").accessibilityLabel("Inspector")
        }
    }

    // MARK: list pane

    private func listPane(_ rows: [MonitorRow], fresh: [MonitorRow], selected: MonitorRow?) -> some View {
        VStack(spacing: 0) {
            FilterBar(focus: $focus)
            VStack(spacing: 0) {
                if !monitor.narrowedBy.isEmpty { MonitorNarrowedBar().transition(.card) }
                if monitor.placeListIsCut { CutListNote().transition(.card) }
                if let problem = monitor.feed.statisticsProblem {
                    Banner(text: problem, kind: .problem).padding(.horizontal, Theme.Spacing.pt12).padding(.bottom, Theme.Spacing.pt6).transition(.card)
                }
            }
            .motion(.standard, value: notices)
            if !monitor.feed.hasData {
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
            } else {
                connectionList(rows, selected: selected)
                    .overlay(alignment: .top) { waitingButton(fresh, behind: rows) }
                    .onHover { pointerOnList = $0 }
                    .onDisappear { pointerOnList = false }
            }
            // Only when something needs saying: the normal "Statistics from the policy service…" line was noise.
            if !monitor.feed.statusIsRoutine {
                Text(monitor.feed.status).font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.Spacing.pt12).padding(.vertical, Theme.Spacing.pt5).lineLimit(3).help(monitor.feed.status)
                    .textSelection(.enabled)
            }
            if state.wrappedValue.showsChart {
                Divider()
                MonitorChartPanel(window: state.chart).transition(.panel(from: .bottom))
            }
        }
        .clipped().focusSection()
    }
    /// What stands between the search field and the list. A change of it is seen moving; the list itself never moves (see `connectionList`).
    private var notices: [Bool] { [!monitor.narrowedBy.isEmpty, monitor.placeListIsCut, monitor.feed.statisticsProblem != nil] }

    @ViewBuilder private func waitingButton(_ fresh: [MonitorRow], behind rows: [MonitorRow]) -> some View {
        let count = list.waiting(fresh, behind: rows)
        if count > 0 {
            Button {
                held = monitor.rows
            } label: {
                Label(tr("%lld new entries", count: count), systemImage: "arrow.up").font(.callout.weight(.medium))
            }
            .buttonStyle(.borderedProminent).controlSize(.small).padding(.top, Theme.Spacing.pt6)
        }
    }

    private func connectionList(_ rows: [MonitorRow], selected: MonitorRow?) -> some View {
        let peak = rows.flatMap { $0.activitySent + $0.activityReceived }.max() ?? 0
        let hidden = monitor.feed.hiddenTraffic
        let items = list.items(rows, hasHidden: monitor.feed.hiddenConnections > 0 || hidden.sent + hidden.received > 0)
        return List(items, selection: state.list.selection) { item in
            listItem(item, selected: selected, peak: peak)
        }
        .listStyle(.plain).accessibilityLabel("Connections").focused($focus, equals: .list)
        .onGeometryChange(for: Bool.self) {
            $0.size.width < WindowLayout.monitorListWithBars
        } action: {
            listIsNarrow = $0
        }
        .onKeyPress(.rightArrow) {
            state.wrappedValue.list.stepIn(rows)
            return .handled
        }
        .onKeyPress(.leftArrow) {
            state.wrappedValue.list.stepOut(rows)
            return .handled
        }
        .onExitCommand { goUp(rows) }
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

    @ViewBuilder private func listItem(_ item: MonitorListState.Item, selected: MonitorRow?, peak: UInt64) -> some View {
        switch item {
        case .row(let r, let depth):
            ConnectionListRow(
                row: r, depth: depth, expanded: list.expanded.contains(r.id), peak: peak, bits: bits,
                showsBars: !listIsNarrow,
                onMap: centre == .map && selected?.id == r.id,
                given: actions.verdict(for: r),
                toggle: { state.wrappedValue.list.toggle(r.id) },
                verdict: { actions.apply($0 ? .allow : .deny, to: r, for: .permanent) }
            )
            .rowCarries { r.carried }
            .contextMenu { MonitorRowMenu(row: r) { why = $0 } }
        case .more(let parent, let count, let depth):
            Button {
                state.wrappedValue.list.showAllChildren(of: parent)
            } label: {
                Text("\(count) more…").font(.callout).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).padding(.leading, CGFloat(depth) * ConnectionListRow.indent + Theme.Spacing.pt36).padding(.vertical, Theme.Spacing.pt2)
            .frame(
                maxWidth: .infinity, alignment: .leading
            )
            .selectionDisabled()
        case .hidden:
            HiddenRow(
                connections: monitor.feed.hiddenConnections, sent: monitor.feed.hiddenTraffic.sent, received: monitor.feed.hiddenTraffic.received, bits: bits
            )
            .selectionDisabled()
        }
    }

    // MARK: centre and inspector

    static let panelWidth: CGFloat = 330
    /// The width of map that must stay free beside the inspector for it to show without being asked for.
    private static let freeMap: CGFloat = 420

    /// The map or the log, whichever the toolbar chose. The map fills the rest of the window and the inspector floats over its
    /// right side; selecting a row flies the camera to that row's servers.
    @ViewBuilder private func centrePane(_ selected: MonitorRow?) -> some View {
        if centre == .map {
            let places = selected.map { Set(monitor.records(for: $0).compactMap { $0.location?.place }) } ?? []
            GeoMapView(
                highlighted: places, closeUp: selected.map { $0.level != .process } ?? false,
                trailingInset: showInspector ? Self.panelWidth + 16 : 0,
                backOut: { goUp(monitor.rows) }
            )
            .overlay(alignment: .topTrailing) {
                if showInspector {
                    inspector(selected).frame(width: Self.panelWidth).frame(maxHeight: .infinity)
                        .glassPanel(cornerRadius: Theme.Radius.pt14).padding(Theme.Spacing.pt8).padding(.bottom, Theme.Spacing.pt26)
                        .transition(.panel(from: .trailing))
                }
            }
            .motion(.standard, value: showInspector)
            .onGeometryChange(for: Bool.self) { [least = Self.panelWidth + Self.freeMap] in
                $0.size.width >= least
            } action: { wide in
                if mapIsWide == nil { Motion.still { mapIsWide = wide } } else { mapIsWide = wide }
            }
        } else {
            MonitorLogPane(row: selected, showAll: { state.wrappedValue.list.selection = nil }, goUp: { goUp(monitor.rows) })
                .focusSection()
        }
    }

    private func inspector(_ row: MonitorRow?) -> some View {
        MonitorInspector(
            row: row, collapsed: state.collapsed, showSummary: { state.wrappedValue.list.selection = nil },
            open: { title in
                // A place that was clicked narrows the list. The row may be outside of it.
                if !state.wrappedValue.list.show(title, in: monitor.rows) {
                    monitor.geo.clearSelection()
                    state.wrappedValue.list.show(title, in: monitor.rows)
                }
            }
        ).focusSection()
    }
}

/// What the keyboard goes to on the Map page.
enum MonitorKeyboardFocus { case search, list }

/// Everything one can do with a row of the list, also offered by the inspector's rows. A site gets the menu a site has everywhere.
struct MonitorRowMenu: View {
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(MonitorActions.self) private var actions
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(Navigator.self) private var navigator
    let row: MonitorRow
    var why: ((MonitorConnection) -> Void)?
    var body: some View {
        // A row through a helper makes rules that name the helper, which only the row's own actions do.
        if row.level != .process, row.via == nil {
            let records = monitor.records(for: row)
            let apps = Set(records.map(\.processPath))
            let newest = records.max { $0.lastSeen < $1.lastSeen }
            SiteMenu(
                [SiteTarget(host: row.title, app: row.program ?? (apps.count == 1 ? apps.first : nil), ruleID: newest?.ruleID, level: row.level)],
                on: .activity,
                why: newest.flatMap { connection in why.map { show in { show(connection) } } },
                decided: { actions.remember($0, for: row) }
            ) { hide }
        } else {
            Group {
                Section("Allow") { ForEach(VerdictDuration.allCases) { d in Button(d.title) { actions.apply(.allow, to: row, for: d) } } }
                Section("Block") { ForEach(VerdictDuration.allCases) { d in Button(d.title) { actions.apply(.deny, to: row, for: d) } } }
            }.disabled(settingsStore.editingLocked)
            Divider()
            Button("Show Rules") { navigator.showRules(for: row.title) }
            Button("Copy Name") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(row.title, forType: .string)
            }
            hide
        }
    }
    @ViewBuilder private var hide: some View {
        Divider()
        Button("Hide Identifying Details…", role: .destructive) { monitor.pendingHide = row }
    }
}

extension MonitorRow {
    /// What the row is while it is dragged: the app, or the site.
    var carried: Carried { level == .process ? .app(subtitle ?? title) : .site(title) }
}

/// The traffic chart under the list, with its zoom and paging controls.
private struct MonitorChartPanel: View {
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(SettingsStore.self) private var settingsStore
    @Binding var window: ChartWindow
    /// The moment under the pointer. While there is one, the figures above are those of its bar.
    @State private var hovered: Date?

    var body: some View {
        let all = monitor.chart
        let pts = window.visible(of: all)
        let point = hovered.flatMap { ChartWindow.point(at: $0, in: pts) }
        let sent = point?.sent ?? pts.reduce(UInt64(0)) { $0 + $1.sent }
        let received = point?.received ?? pts.reduce(UInt64(0)) { $0 + $1.received }
        VStack(spacing: 8) {
            // In a narrow column the words go, not the numbers: the arrows say the same.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    TrafficCapsule(direction: .sent, bytes: sent, label: "sent")
                    TrafficCapsule(direction: .received, bytes: received, label: "received")
                }
                HStack(spacing: 8) {
                    TrafficCapsule(direction: .sent, bytes: sent)
                    TrafficCapsule(direction: .received, bytes: received)
                }
            }
            TrafficChart(points: pts, bits: settingsStore.settings.controlCenter.rateUnit == .bits, hovered: $hovered).frame(height: 96)
            controls(count: all.count, pts, at: point?.date)
        }
        .padding(.horizontal, Theme.Spacing.pt10).padding(.top, Theme.Spacing.pt8).padding(.bottom, Theme.Spacing.pt10).background(.bar)
    }

    private func controls(count: Int, _ pts: [ChartPoint], at moment: Date?) -> some View {
        return HStack(spacing: 6) {
            HStack(spacing: 2) {
                chartButton("minus.magnifyingglass", "Zoom Out", disabled: !window.canZoomOut) { window.zoomOut(count: count) }.accessibilityLabel(
                    Text(verbatim: "\(tr("Traffic Chart")), \(tr("Zoom Out"))"))
                chartButton("plus.magnifyingglass", "Zoom In", disabled: !window.canZoomIn(count: count)) { window.zoomIn() }
                    .accessibilityLabel(Text(verbatim: "\(tr("Traffic Chart")), \(tr("Zoom In"))"))
            }.padding(.horizontal, Theme.Spacing.pt4).background(Theme.panelBackground, in: Capsule())
            HStack(spacing: 2) {
                chartButton("chevron.left", "Earlier", disabled: !window.canPageEarlier(count: count)) { window.pageEarlier(count: count) }
                let span = ChartWindow.spanText(pts, range: monitor.range, atNewest: window.isAtNewest)
                Text(verbatim: moment.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? span)
                    .font(.callout).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
                chartButton("chevron.right", "Later", disabled: window.isAtNewest) { window.pageLater(count: count) }
            }.padding(.horizontal, Theme.Spacing.pt4).background(Theme.panelBackground, in: Capsule())
            HStack(spacing: 2) {
                chartButton("arrow.right.to.line", "Newest", disabled: window.isAtNewest) { window.showNewest() }
                chartButton("binoculars", "Show the Whole Range", disabled: window.isWholeRange) { window.reset() }
            }.padding(.horizontal, Theme.Spacing.pt4).background(Theme.panelBackground, in: Capsule())
        }
    }

    private func chartButton(_ symbol: String, _ label: LocalizedStringKey, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 22, height: 24).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(disabled ? Color.secondary.opacity(0.5) : .primary).disabled(disabled).help(label).accessibilityLabel(
                Text(label))
    }
}

// MARK: building blocks

private extension MonitorRange {
    /// The label of the time-range button ("1h").
    var short: String {
        switch self {
        case .fiveMinutes: "5m"
        case .hour: "1h"
        case .day: "24h"
        case .week: "7d"
        case .month: "30d"
        case .year: "1y"
        case .all: tr("All")
        }
    }
}

/// Search field with the incoming and denied filters and the time-range button, as one rounded bar.
private struct FilterBar: View {
    @Environment(MonitorScreenModel.self) private var monitor
    var focus: FocusState<MonitorKeyboardFocus?>.Binding
    var body: some View {
        @Bindable var monitor = monitor
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search", text: $monitor.search).textFieldStyle(.plain).focused(focus, equals: .search).accessibilityLabel("Search connections")
                .onExitCommand {
                    if monitor.search.isEmpty { focus.wrappedValue = .list } else { monitor.search = "" }
                }
                .onSubmit { focus.wrappedValue = .list }
                .background {
                    // Command-F goes to the search field, as everywhere on the Mac.
                    Button("Search") { focus.wrappedValue = .search }.keyboardShortcut("f", modifiers: .command).opacity(0).accessibilityHidden(true)
                }
            if !monitor.search.isEmpty {
                Button {
                    monitor.search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain).help("Clear Search").accessibilityLabel("Clear Search")
            }
            Divider().frame(height: 16)
            toggle("arrow.down.left", "Only show incoming connections", on: monitor.filter == .incoming) { monitor.toggleFilter(.incoming) }
            toggle("xmark.rectangle", "Only show blocked connections", on: monitor.filter == .denied) { monitor.toggleFilter(.denied) }
            Divider().frame(height: 16)
            Menu {
                Picker("Time range", selection: Binding(get: { monitor.range }, set: { monitor.range = $0 })) {
                    ForEach(MonitorRange.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.inline)
            } label: {
                Label(monitor.range.short, systemImage: "clock").labelStyle(.titleAndIcon)
            }
            .menuStyle(.borderlessButton).fixedSize().help("Select displayed time range").accessibilityLabel(Text("Time range: \(monitor.range.title)"))
        }
        .padding(.horizontal, Theme.Spacing.pt10).padding(.vertical, Theme.Spacing.pt6)
        .background(.quaternary.opacity(0.6), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.2)))
        .padding(.horizontal, Theme.Spacing.pt12).padding(.vertical, Theme.Spacing.pt10)
    }
    private func toggle(_ symbol: String, _ help: LocalizedStringKey, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: Theme.FontSize.pt13, weight: .medium)).frame(width: 26, height: 22)
                .foregroundStyle(on ? Color.white : .secondary).background(
                    on ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.pt6))
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(Text(help)).accessibilityAddTraits(on ? [.isToggle, .isSelected] : .isToggle)
    }
}

/// App icon for a process, or a tinted symbol tile for a domain, host or address.
struct EntityIcon: View {
    let level: MonitorLevel
    let path: String?
    var size: CGFloat = 26
    var body: some View {
        if level == .process, let path {
            AppIcon(path: path, size: size)
        } else {
            Image(systemName: symbol).font(.system(size: size * 0.5, weight: .medium)).foregroundStyle(.white)
                .frame(width: size, height: size).background(tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.24)).accessibilityHidden(true)
        }
    }
    private var symbol: String {
        switch level {
        case .process: "terminal"
        case .domain: "globe"
        case .host: "server.rack"
        case .address: "number"
        }
    }
    private var tint: Color {
        switch level {
        case .process: .gray
        case .domain: .blue
        case .host: .indigo
        case .address: .teal
        }
    }
}

@MainActor enum IconCache {
    private static var cache: [String: NSImage?] = [:]
    static func empty() { cache = [:] }
    /// The icon of the application that contains the executable; nil when the file does not exist on this Mac.
    static func icon(forExecutable path: String) -> NSImage? {
        if let hit = cache[path] { return hit }
        var target = path
        if let r = path.range(of: ".app/") { target = String(path[..<r.upperBound].dropLast()) }
        // Safari in the Applications folder is a link, and a link's icon carries the alias arrow.
        target = URL(fileURLWithPath: target).resolvingSymlinksInPath().path
        let image = FileManager.default.fileExists(atPath: target) ? NSWorkspace.shared.icon(forFile: target) : nil
        cache[path] = .some(image)
        return image
    }
}

/// The map counts every connection of the range, the list holds the newest ones: without a word the numbers seem to disagree.
private struct CutListNote: View {
    var body: some View {
        Text("Only the newest connections are listed here. The map counts all of them.").font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Theme.Spacing.pt12).padding(.bottom, Theme.Spacing.pt6)
    }
}

/// When a row was busy over the time range, as in the reference: one thin column per bucket, sent (purple) above the
/// middle line and received (blue) below, on a logarithmic scale shared by every row.
private struct ActivityStrip: View {
    let sent: [UInt64], received: [UInt64], peak: UInt64
    let totalSent: UInt64, totalReceived: UInt64
    let bits: Bool
    var body: some View {
        Canvas { context, size in
            let n = max(sent.count, 1)
            let w = size.width / CGFloat(n)
            let mid = size.height / 2
            context.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: size.height)), with: .color(.secondary.opacity(0.10)))
            func h(_ v: UInt64) -> CGFloat { v == 0 || peak == 0 ? 0 : max(1, CGFloat(log1p(Double(v)) / log1p(Double(peak))) * (mid - 0.5)) }
            for i in 0..<sent.count {
                let x = CGFloat(i) * w + 0.5
                let bw = max(1, w - 1)
                let up = h(sent[i])
                let down = h(i < received.count ? received[i] : 0)
                if up > 0 { context.fill(Path(CGRect(x: x, y: mid - up, width: bw, height: up)), with: .color(Theme.sent)) }
                if down > 0 { context.fill(Path(CGRect(x: x, y: mid, width: bw, height: down)), with: .color(Theme.received)) }
            }
        }
        .frame(width: 48, height: 16).clipShape(RoundedRectangle(cornerRadius: Theme.Radius.pt3))
        .help("↑ \(ByteFormat.string(totalSent, bits: bits))  ↓ \(ByteFormat.string(totalReceived, bits: bits))")
    }
}

/// One line of the connection list: disclosure, icon, name, traffic bars and the allow / deny chip.
private struct ConnectionListRow: View {
    let row: MonitorRow
    let depth: Int
    let expanded: Bool
    let peak: UInt64
    let bits: Bool
    /// Off in a narrow list, where the name needs the room.
    var showsBars = true
    /// The map is following this row: a binoculars mark after the name, as in the reference.
    var onMap = false
    /// The verdict a person gave here a moment ago.
    var given: Action?
    let toggle: () -> Void
    let verdict: (Bool) -> Void
    static let indent: CGFloat = 16
    private var expandable: Bool { row.children?.isEmpty == false }
    /// Whether the rows under it show.
    private var spokenFold: String { expandable ? ", " + (expanded ? tr("Expanded") : tr("Collapsed")) : "" }
    /// The verdict given here, else what happened at the time: all allowed, all denied, or mixed (neither half lit).
    private var allowed: Bool? { given.map { $0 == .allow } ?? row.uniformOutcome }
    var body: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: CGFloat(depth) * Self.indent, height: 1)
            Button(action: toggle) {
                Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.secondary).rotationEffect(.degrees(expanded ? 90 : 0)).frame(
                    width: 12, height: 20
                ).contentShape(Rectangle())
            }.buttonStyle(.plain).focusable(false).opacity(expandable ? 1 : 0).disabled(!expandable)
            EntityIcon(level: row.level, path: row.subtitle, size: depth == 0 ? 20 : 16)
            HStack(spacing: 4) {
                Text(row.title).font(.system(size: depth == 0 ? Theme.FontSize.pt13_5 : Theme.FontSize.pt12_5, weight: depth == 0 ? .semibold : .regular))
                    .lineLimit(1).truncationMode(.middle)
                if row.connections > 1 { Text("(\(row.connections))").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if onMap {
                    Image(systemName: "binoculars.fill").font(.caption).foregroundStyle(.secondary).help("The map shows where these connections went")
                }
            }
            Spacer(minLength: 6)
            if showsBars {
                ActivityStrip(
                    sent: row.activitySent, received: row.activityReceived, peak: peak, totalSent: row.sent, totalReceived: row.received, bits: bits)
            }
            AllowDenyChip(allowed: allowed, onChange: verdict)
                .motion(.lively, value: allowed).help("Allow or block permanently")
        }
        .frame(height: 24)
        // Its buttons are for the pointer. As three stops for the Tab key in each row they kept the keyboard in the list for good; the arrow keys
        // fold a row, and the inspector allows and blocks.
        // One element: read piece by piece, the row said its traffic twice and "Expand, button" between the name and the numbers.
        .accessibilityElement(children: .ignore)
        // All of it is the label: of a table cell VoiceOver does not say the value.
        .accessibilityLabel(Text(verbatim: row.title + ", " + row.spokenFacts(outcome: allowed, isOnMap: onMap, bits: bits) + spokenFold))
        .accessibilityActions {
            if expandable { Button(expanded ? "Collapse" : "Expand", action: toggle) }
            Button("Allow Permanently") { verdict(true) }
            Button("Block Permanently") { verdict(false) }
        }
    }
}

/// Traffic that was hidden from the monitor, summed into one line.
private struct HiddenRow: View {
    let connections: UInt64, sent: UInt64, received: UInt64
    let bits: Bool
    var body: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: 12, height: 1)
            Image(systemName: "eye.slash").font(.caption).foregroundStyle(.white).frame(width: 20, height: 20).background(
                Color.gray.gradient, in: RoundedRectangle(cornerRadius: Theme.Radius.pt5)
            ).accessibilityHidden(true)
            Text("Hidden Connections").font(.system(size: Theme.FontSize.pt13_5, weight: .semibold)).lineLimit(1)
            if connections > 0 { Text("(\(connections))").font(.caption).foregroundStyle(.secondary) }
            Spacer(minLength: 6)
            Text(ByteFormat.string(sent + received, bits: bits)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(height: 24).accessibilityElement(children: .combine)
    }
}

/// The header card of the log and the inspector: icon, bold title and a gray detail line.
struct PaneHeader: View {
    let symbol: String
    let title: String
    let subtitle: String
    var padded = true
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: Theme.FontSize.pt24, weight: .regular)).foregroundStyle(.quiet).frame(width: 36).accessibilityHidden(
                true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title).font(.title2.weight(.bold)).lineLimit(1).truncationMode(.middle)
                Text(verbatim: subtitle).font(.callout).foregroundStyle(.quiet).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, padded ? Theme.Spacing.pt14 : 0).padding(.vertical, padded ? Theme.Spacing.pt10 : 0)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

/// Bars up for sent, bars down for received, around one center line.
private struct TrafficChart: View {
    let points: [ChartPoint]
    let bits: Bool
    @Binding var hovered: Date?
    private var nothing: some View {
        Text("No traffic recorded in this range").font(.callout).foregroundStyle(.quiet).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt8))
    }
    private var summary: String {
        let sent = points.reduce(0) { $0 + $1.sent }
        let received = points.reduce(0) { $0 + $1.received }
        return tr("Sent %@, received %@", ByteFormat.string(sent, bits: bits), ByteFormat.string(received, bits: bits))
    }
    var body: some View {
        if points.isEmpty {
            nothing
        } else {
            let step = ChartWindow.step(points)
            let top = max(1, Double(points.map { max($0.sent, $0.received) }.max() ?? 1)) * 1.1
            let span = (points.last?.date.timeIntervalSince(points.first?.date ?? .now) ?? 0) + step
            Chart(points) { p in
                BarMark(xStart: .value("Time", p.date), xEnd: .value("Time", p.date.addingTimeInterval(step * 0.8)), y: .value("Sent", Double(p.sent)))
                    .foregroundStyle(Theme.sent)
                BarMark(xStart: .value("Time", p.date), xEnd: .value("Time", p.date.addingTimeInterval(step * 0.8)), y: .value("Received", -Double(p.received)))
                    .foregroundStyle(Theme.received)
                if let hovered, ChartWindow.point(at: hovered, in: points) == p {
                    RectangleMark(xStart: .value("Time", p.date), xEnd: .value("Time", p.date.addingTimeInterval(step * 0.8))).foregroundStyle(
                        Color.primary.opacity(0.12))
                }
            }
            .chartOverlay { chart in
                Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
                    if case .active(let place) = phase { hovered = chart.value(atX: place.x, as: Date.self) } else { hovered = nil }
                }
            }
            .chartYScale(domain: -top...top)
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Color.secondary.opacity(0.3))
                    AxisValueLabel { if let d = v.as(Double.self) { Text(ByteFormat.string(UInt64(abs(d)), bits: bits)).font(.caption2) } }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3])).foregroundStyle(Color.secondary.opacity(0.5))
                    AxisValueLabel(format: span > 36 * 3600 ? .dateTime.month().day().hour().minute() : .dateTime.hour().minute(), anchor: .topLeading).font(
                        .caption2)
                }
            }
            // The sums in one line. The bars were read one by one, each as a range of bytes below and above zero.
            .readsAs(tr("Traffic chart") + ", " + summary)
        }
    }
}

/// How the list stays where it is and keeps up with the selection: held under the pointer, one level up on Escape.
private struct ListKeeping: ViewModifier {
    @Environment(MonitorScreenModel.self) private var monitor
    let rows: [MonitorRow]
    let holding: Bool
    @Binding var held: [MonitorRow]?
    @Binding var state: MonitorPageState
    @Binding var why: MonitorConnection?
    let arrangement: [String]
    let goUp: () -> Void

    func body(content: Content) -> some View {
        content
            .onExitCommand(perform: goUp)
            .onChange(of: holding, initial: true) { _, holds in held = holds ? monitor.rows : nil }
            // A choice of what to list or how shows at once.
            .onChange(of: arrangement) { if holding { held = monitor.rows } }
            .onChange(of: state.list.pendingSelect) { _, _ in state.list.selectPending(in: monitor.rows) }
            .whySheet($why)
    }
}
