import SwiftUI
import Charts
import PolicyWire
import PolicyCore

/// The Network Monitor. Layout follows the reference: three columns. Left: search, the connection list and the traffic chart under it.
/// Middle: the world map or, instead of it, the connection log (never both). Right: the inspector. All of them switch on and off from the title bar.
public struct MonitorWindowView: View {
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(TemporaryVerdicts.self) private var verdicts
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var focus: MonitorKeyboardFocus?
    /// Unknown until the map was measured once. Until then the inspector waits, or it would slide in and out again as the page opens.
    @State private var mapIsWide: Bool?
    @State private var pageWidth: CGFloat = 0
    /// Wider for a moment when the map takes the middle, see `giveListItsWidthBack`.
    @State private var listMinimum = WindowLayout.monitorList
    /// The rows as they stood when the pointer came to the list or a row was picked, so that nothing moves under the hand.
    @State private var held: [MonitorRow]?
    @State private var pointerOnList = false
    @State private var why: MonitorConnection?
    @State private var showsFilterOptions = false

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

    /// The page only lays out its columns. It does not read the connections: with every poll the map and the chart were made again for the list.
    public var body: some View {
        // With the map, the inspector floats over it as a glass panel, as in the reference, and the map frames places in the
        // part left uncovered. With the log, or nothing in the middle, it is an ordinary third column.
        HSplitView {
            if centre == .none {
                listPane.frame(minWidth: WindowLayout.monitorList, maxWidth: .infinity, maxHeight: .infinity)
            } else {
                listPane.frame(
                    minWidth: listMinimum, idealWidth: WindowLayout.monitorListIdeal, maxWidth: 520, maxHeight: .infinity)
                centrePane.frame(
                    minWidth: centre == .map ? WindowLayout.monitorMap : WindowLayout.monitorLog, idealWidth: 900, maxWidth: .infinity,
                    maxHeight: .infinity)
            }
            if showInspector, centre != .map {
                inspector.frame(minWidth: WindowLayout.monitorInspector, idealWidth: 330, maxWidth: 460, maxHeight: .infinity)
                    .background(.background.secondary)
            }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            pageWidth = $0
        }
        .modifier(ListKeeping(holding: pointerOnList || list.selection != nil, held: $held, state: state, why: $why))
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
        // In the main window a notice can stand above the page, and the two together may not be higher than the window.
        .frame(minWidth: WindowLayout.monitor, idealWidth: 1300, minHeight: embedded ? 0 : WindowLayout.mainHeight, idealHeight: 800)
        .whileSeen({ monitor.feed.watch() }, stop: { monitor.feed.unwatch() })
    }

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

    // MARK: columns

    private var listPane: some View { MonitorListPane(state: state, held: $held, pointerIsOver: { pointerOnList = $0 }, why: $why, focus: $focus) }

    static let panelWidth: CGFloat = 330
    /// The width of map that must stay free beside the inspector for it to show without being asked for.
    private static let freeMap: CGFloat = 420

    /// The map or the log, whichever the toolbar chose. The map fills the rest of the window and the inspector floats over its
    /// right side; selecting a row flies the camera to that row's servers.
    @ViewBuilder private var centrePane: some View {
        if centre == .map {
            MonitorMapPane(list: list, held: held, trailingInset: showInspector ? Self.panelWidth + 16 : 0, backOut: goUp)
                .overlay(alignment: .topTrailing) {
                    if showInspector {
                        inspector.frame(width: Self.panelWidth).frame(maxHeight: .infinity)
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
            SelectedRowReader(list: list, held: held) { MonitorLogPane(row: $0, showAll: { state.wrappedValue.list.selection = nil }, goUp: goUp) }
                .focusSection()
        }
    }

    private var inspector: some View {
        SelectedRowReader(list: list, held: held) { row in
            MonitorInspector(
                row: row, collapsed: state.collapsed, showSummary: { state.wrappedValue.list.selection = nil },
                open: { top in
                    // A place that was clicked narrows the list. The row may be outside of it.
                    if !state.wrappedValue.list.show(top.title, of: top.program, in: monitor.rows) {
                        monitor.geo.clearSelection()
                        state.wrappedValue.list.show(top.title, of: top.program, in: monitor.rows)
                    }
                }
            )
        }.focusSection()
    }
    private func goUp() { monitor.goUp(&state.wrappedValue.list, rows: monitor.rows) }
}

/// Reads the row selected in the list, for a column beside it. Only that column is made again when its numbers change.
private struct SelectedRowReader<Content: View>: View {
    @Environment(MonitorScreenModel.self) private var monitor
    let list: MonitorListState
    let held: [MonitorRow]?
    @ViewBuilder let content: (MonitorRow?) -> Content
    var body: some View { content(monitor.selectedRow(of: list, held: held)) }
}

/// The map beside the list. It follows the selected row, and is made again only when that row goes to other places.
private struct MonitorMapPane: View {
    @Environment(MonitorScreenModel.self) private var monitor
    let list: MonitorListState
    let held: [MonitorRow]?
    let trailingInset: CGFloat
    let backOut: () -> Void
    var body: some View {
        let selected = monitor.selectedRow(of: list, held: held)
        let places = selected.map { Set(monitor.records(for: $0).compactMap { $0.location?.place }) } ?? []
        GeoMapView(highlighted: places, closeUp: selected.map { $0.level != .process } ?? false, trailingInset: trailingInset, backOut: backOut).equatable()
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
                [
                    SiteTarget(
                        host: row.title, app: row.program ?? (apps.count == 1 ? apps.first : nil), ruleID: newest?.ruleID, level: row.level,
                        connections: records)
                ],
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
            Button("Show Rules") { navigator.showRules(for: row.rulesSearch) }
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
struct MonitorChartPanel: View {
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
            TrafficChart(points: pts, bits: settingsStore.settings.controlCenter.rateUnit == .bits, hovered: hovered) { hovered = $0 }.equatable().frame(
                height: 96)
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
///
/// Compared by its numbers: Charts takes long to lay out, and most polls bring the same bars.
private struct TrafficChart: View, @preconcurrency Equatable {
    let points: [ChartPoint]
    let bits: Bool
    let hovered: Date?
    let hover: (Date?) -> Void
    static func == (a: TrafficChart, b: TrafficChart) -> Bool { a.points == b.points && a.bits == b.bits && a.hovered == b.hovered }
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
                    if case .active(let place) = phase { hover(chart.value(atX: place.x, as: Date.self)) } else { hover(nil) }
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
