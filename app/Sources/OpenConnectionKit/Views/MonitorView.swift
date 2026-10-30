import SwiftUI
import Charts
import ConnectionHistory
import PolicyWire
import PolicyCore

/// The Network Monitor. Layout follows the reference: three columns. Left: search, the connection list and the traffic chart under it.
/// Middle: the world map or, instead of it, the connection log (never both). Right: the inspector. All of them switch on and off from the title bar.
public struct MonitorWindowView: View {
    @Bindable var model: AppModel
    @State private var selection: String?
    @State private var expanded: Set<String> = []
    /// Parents whose full child list is shown ("N more…" was clicked). The empty id stands for the top level.
    @State private var showAll: Set<String> = []
    @State private var seeded = false
    @State private var collapsed: Set<String> = []
    @State private var showInspector = true
    @State private var pendingSelect = ProcessInfo.processInfo.environment["OPENCONNECTION_MONITOR_SELECT"]
    @State private var showChart = true
    /// Chart zoom (each step halves the visible part of the loaded series) and how many points the window is paged back from the newest.
    @State private var zoom = 0
    @State private var pageBack = 0
    @Environment(\.openWindow) private var openWindow
    private var monitor: MonitorModel { model.monitor }
    private var bits: Bool { model.store.settings.controlCenter.rateUnit == .bits }
    private static let childLimit = 4, topLimit = 200, minWindow = 6

    /// Shown as the main window's Activity section rather than in its own window.
    var embedded = false
    public init(model: AppModel, embedded: Bool = false) {
        self.model = model
        self.embedded = embedded
    }

    /// Ids from the top level down to the first row titled `title`.
    static func path(to title: String, in rows: [MonitorRow]) -> [String]? {
        for r in rows {
            if r.title == title { return [r.id] }
            if let c = r.children, let rest = path(to: title, in: c) { return [r.id] + rest }
        }
        return nil
    }

    private func find(_ id: String?, in rows: [MonitorRow]) -> MonitorRow? {
        guard let id else { return nil }
        for r in rows {
            if r.id == id { return r }
            if let c = r.children, let f = find(id, in: c) { return f }
        }
        return nil
    }

    /// What the middle column shows. The map and the log replace each other; with neither, the list and the chart fill the window.
    private enum Centre { case map, log, none }
    private var centre: Centre { monitor.geo.visible ? .map : monitor.showLog ? .log : .none }
    /// The map and the log are offered once per run in the map-first layout of the reference; after that the toolbar decides.
    @MainActor private enum FirstOpen { static var done = false }

    public var body: some View {
        let rows = monitor.rows
        let selected = find(selection, in: rows)
        // With the map, the inspector floats over it as a glass panel, as in the reference, and the map frames places in the
        // part left uncovered. With the log, or nothing in the middle, it is an ordinary third column.
        HSplitView {
            if centre == .none {
                listPane(rows, selected: selected).frame(minWidth: 320, maxWidth: .infinity)
            } else {
                listPane(rows, selected: selected).frame(minWidth: 320, idealWidth: 380, maxWidth: 520)
                centrePane(selected).frame(minWidth: centre == .map ? 560 : 320, idealWidth: 900, maxWidth: .infinity)
            }
            if showInspector, centre != .map {
                inspector(selected).frame(minWidth: 280, idealWidth: 330, maxWidth: 460).background(.background.secondary)
            }
        }
        .navigationTitle(embedded ? tr("Activity") : tr("Network Monitor"))
        .background {
            if !embedded { WindowLevelSetter(floating: model.store.settings.monitor.floatOnTop) }
        }
        .toolbar { toolbarContent }
        .errorAlert(Binding(get: { model.verdicts.lastError }, set: { if $0 == nil { model.verdicts.lastError = nil } }))
        .confirmationDialog(
            "Remove identifying details?", isPresented: Binding(get: { monitor.pendingHide != nil }, set: { if !$0 { monitor.pendingHide = nil } }),
            titleVisibility: .visible
        ) {
            Button("Hide \(monitor.pendingHide?.flowIDs.count ?? 0) connection(s)", role: .destructive) {
                if let r = monitor.pendingHide { Task { await monitor.hide(r) } }
            }
            Button("Cancel", role: .cancel) { monitor.pendingHide = nil }
        } message: {
            Text(
                """
                Current history keeps aggregated traffic but loses the application, destination and per-connection details. Older backups may still \
                contain them.
                """
            )
        }
        .onChange(of: rows.first?.id, initial: true) { _, first in
            if !seeded, let first {
                expanded.insert(first)
                seeded = true
            }
        }
        .onChange(of: monitor.range) { _, _ in
            zoom = 0
            pageBack = 0
            Task { await monitor.refresh() }
        }
        // A click on a pin shows that place in the inspector, so the row selection gives way to it, and the (now filtered) list
        // opens down to the servers at that place.
        .onChange(of: monitor.geo.selection) { _, places in
            guard !places.isEmpty else { return }
            selection = nil
            func open(_ rs: [MonitorRow], depth: Int) {
                for r in rs where depth < 3 {
                    if let c = r.children {
                        expanded.insert(r.id)
                        open(c, depth: depth + 1)
                    }
                }
            }
            if rows.count <= 40 { open(rows, depth: 0) }
        }
        .task {
            if !FirstOpen.done {
                FirstOpen.done = true
                monitor.showLog = false
                monitor.geo.visible = true
            }
            if ProcessInfo.processInfo.environment["OPENCONNECTION_SHOW_MAP"] == "1" {
                monitor.showLog = false
                monitor.geo.visible = true
            }
            await monitor.refresh()
        }
        // Screenshots and checks: start with the row of this name selected, its parents open, once the rows have arrived.
        .onChange(of: rows.count, initial: true) { _, _ in
            guard let name = pendingSelect, let path = Self.path(to: name, in: rows) else { return }
            pendingSelect = nil
            expanded.formUnion(path.dropLast())
            selection = path.last
        }
        .frame(minWidth: 900, idealWidth: 1300, minHeight: 560, idealHeight: 800)
        .onAppear { monitor.watch() }.onDisappear { monitor.unwatch() }
    }

    // MARK: toolbar

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            Menu {
                Picker("Group By", selection: Binding(get: { monitor.hierarchy }, set: { monitor.hierarchy = $0 })) {
                    ForEach(MonitorHierarchy.allCases) { Text($0.title).tag($0) }
                }
                Picker("Sort By", selection: Binding(get: { monitor.sort }, set: { monitor.sort = $0 })) {
                    ForEach(MonitorSort.allCases) { Text($0.title).tag($0) }
                }
                Picker("Show", selection: Binding(get: { monitor.filter }, set: { monitor.filter = $0 })) {
                    ForEach(monitor.availableFilters) { Text($0.title).tag($0) }
                }
                Divider()
                Toggle(isOn: Binding(get: { monitor.includeLocalNetwork }, set: { monitor.includeLocalNetwork = $0 })) {
                    Label("Local network", systemImage: "house")
                }
                if model.store.isRemote {
                    Picker(
                        "Whose connections",
                        selection: Binding(
                            get: { monitor.userScope },
                            set: {
                                monitor.userScope = $0
                                Task { await monitor.refresh() }
                            })
                    ) { ForEach(MonitorUserScope.allCases) { Text($0.title).tag($0) } }
                    .help("The all-users view needs an administrator and “Hide my connections from other users” turned off.")
                }
                Divider()
                Button {
                    Task { await monitor.refresh() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }.disabled(!monitor.hasSource || monitor.busy)
            } label: {
                Label("Filter options", systemImage: "slider.horizontal.3")
            }
            .help("Group, sort and filter the connection list").accessibilityLabel("Filter options")
            Toggle(isOn: $showChart) { Label("Traffic chart", systemImage: "chart.bar") }.toggleStyle(.button).keyboardShortcut("t", modifiers: .command)
                .help("Show or hide the traffic chart under the list").accessibilityLabel("Traffic chart")
            Toggle(
                isOn: Binding(
                    get: { centre == .log },
                    set: { on in
                        monitor.showLog = on
                        if on { monitor.geo.visible = false }
                    })
            ) { Label("Connection log", systemImage: "list.bullet.rectangle") }
            .toggleStyle(.button).keyboardShortcut("g", modifiers: .command).help("Show the connection log instead of the map").accessibilityLabel(
                "Connection log")
            Toggle(
                isOn: Binding(
                    get: { centre == .map },
                    set: { on in
                        monitor.geo.visible = on
                        if on {
                            monitor.showLog = false
                            Task { await monitor.refresh() }
                        }
                    })
            ) { Label("Map", systemImage: "map") }
            .toggleStyle(.button).keyboardShortcut("l", modifiers: .command).help("Show where connections went instead of the log").accessibilityLabel(
                "World map")
            Toggle(isOn: $showInspector) { Label("Inspector", systemImage: "info.circle") }.toggleStyle(.button).keyboardShortcut("i", modifiers: .command)
                .help("Show or hide the inspector").accessibilityLabel("Inspector")
        }
    }

    // MARK: list pane

    private enum ListItem: Identifiable {
        case row(MonitorRow, depth: Int)
        case more(parent: String, count: Int, depth: Int)
        case hidden
        var id: String {
            switch self {
            case .row(let r, _): r.id
            case .more(let p, _, _): "more:" + p
            case .hidden: "hidden-connections"
            }
        }
    }

    private func items(_ rows: [MonitorRow]) -> [ListItem] {
        var out: [ListItem] = []
        func add(_ r: MonitorRow, _ depth: Int) {
            out.append(.row(r, depth: depth))
            guard expanded.contains(r.id), let kids = r.children else { return }
            let limit = showAll.contains(r.id) ? kids.count : Self.childLimit
            for k in kids.prefix(limit) { add(k, depth + 1) }
            if kids.count > limit { out.append(.more(parent: r.id, count: kids.count - limit, depth: depth + 1)) }
        }
        let limit = showAll.contains("") ? rows.count : Self.topLimit
        for r in rows.prefix(limit) { add(r, 0) }
        if rows.count > limit { out.append(.more(parent: "", count: rows.count - limit, depth: 0)) }
        if monitor.hiddenConnections > 0 || monitor.hiddenTraffic.sent + monitor.hiddenTraffic.received > 0 { out.append(.hidden) }
        return out
    }

    private func listPane(_ rows: [MonitorRow], selected: MonitorRow?) -> some View {
        VStack(spacing: 0) {
            FilterBar(monitor: monitor)
            if monitor.geo.hasSelection { placeFilterChip }
            if monitor.onlyPrivateRelay { relayFilterChip }
            if let problem = monitor.statisticsProblem { Banner(text: problem, tint: .red).padding(.horizontal, 12).padding(.bottom, 6) }
            if !monitor.hasData {
                ContentUnavailableView {
                    Label("No service history", systemImage: "clock")
                } description: {
                    Text(monitor.status + " Connect the policy service in the main window, or load demonstration history below.")
                } actions: {
                    Button("Show Demonstration History") { Task { await DemoHistory.install(in: model) } }
                }
            } else {
                connectionList(rows, selected: selected)
            }
            // Only when something needs saying: the normal "Statistics from the policy service…" line was noise.
            if !monitor.status.hasPrefix("Statistics from the policy service") {
                Text(monitor.status).font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 5).lineLimit(1).truncationMode(.tail).help(monitor.status).textSelection(.enabled)
            }
            if showChart {
                Divider()
                chartPanel
            }
        }
    }

    /// Says that the list is limited to the places clicked on the map, with a way back.
    private var placeFilterChip: some View {
        let names = monitor.geo.markers.filter { monitor.geo.selection.contains($0.id) }.map(\.title)
        return HStack(spacing: 6) {
            Image(systemName: "mappin.circle.fill").foregroundStyle(Color.accentColor)
            Text(verbatim: names.count == 1 ? names[0] : "\(names.count) " + tr("places")).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            Button("Show All Places") { monitor.geo.clearSelection() }.buttonStyle(.link).font(.callout)
        }
        .padding(.horizontal, 10).padding(.vertical, 5).background(Color.accentColor.opacity(0.14), in: Capsule()).padding(.horizontal, 12).padding(.bottom, 6)
        .accessibilityElement(children: .contain)
    }

    private var relayFilterChip: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.icloud.fill").foregroundStyle(Color.accentColor)
            Text("Private Relay").font(.callout.weight(.medium))
            Spacer(minLength: 4)
            Button("Show All") { monitor.onlyPrivateRelay = false }.buttonStyle(.link).font(.callout)
        }
        .padding(.horizontal, 10).padding(.vertical, 5).background(Color.accentColor.opacity(0.14), in: Capsule()).padding(.horizontal, 12).padding(.bottom, 6)
    }

    private func connectionList(_ rows: [MonitorRow], selected: MonitorRow?) -> some View {
        let peak = rows.flatMap { $0.activitySent + $0.activityReceived }.max() ?? 0
        return List(items(rows), selection: $selection) { item in
            switch item {
            case .row(let r, let depth):
                ConnectionListRow(
                    row: r, depth: depth, expanded: expanded.contains(r.id), peak: peak, bits: bits,
                    onMap: centre == .map && selected?.id == r.id,
                    toggle: { if expanded.contains(r.id) { expanded.remove(r.id) } else { expanded.insert(r.id) } },
                    verdict: { apply($0 ? .allow : .deny, r, .permanent) }
                )
                .contextMenu { rowMenu(r) }
            case .more(let parent, let count, let depth):
                Button {
                    showAll.insert(parent)
                } label: {
                    Text("\(count) more…").font(.callout).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).padding(.leading, CGFloat(depth) * ConnectionListRow.indent + 36).padding(.vertical, 2).frame(
                    maxWidth: .infinity, alignment: .leading
                )
                .selectionDisabled()
            case .hidden:
                HiddenRow(connections: monitor.hiddenConnections, sent: monitor.hiddenTraffic.sent, received: monitor.hiddenTraffic.received, bits: bits)
                    .selectionDisabled()
            }
        }
        .listStyle(.plain)
        // Rows keep their identity and height, and nothing animates while the list changes: animated rows were drawn on top of each other.
        .transaction { $0.animation = nil }
        .overlay {
            if rows.isEmpty {
                ContentUnavailableView(
                    "No matching connections", systemImage: "line.3.horizontal.decrease.circle", description: Text("Change the time range or filters."))
            }
        }
    }

    @ViewBuilder private func rowMenu(_ row: MonitorRow) -> some View {
        Menu("Allow") { ForEach(VerdictDuration.allCases) { d in Button(d.title) { apply(.allow, row, d) } } }
        Menu("Deny") { ForEach(VerdictDuration.allCases) { d in Button(d.title) { apply(.deny, row, d) } } }
        Divider()
        Button("Show Rules") {
            model.showRules(for: row.title)
            openWindow(id: "main")
        }
        Button("Copy Name") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(row.title, forType: .string)
        }
        Divider()
        Button("Hide Identifying Details…", role: .destructive) { monitor.pendingHide = row }
    }

    private func apply(_ action: Action, _ row: MonitorRow, _ duration: VerdictDuration) {
        model.verdicts.apply(action: action, row: row, in: monitor, duration: duration)
        model.simulation.refresh()
    }

    // MARK: chart

    /// The part of the loaded series that is on screen after zooming and paging.
    private func visibleChart(_ all: [ChartPoint]) -> [ChartPoint] {
        guard all.count > Self.minWindow else { return all }
        let size = min(all.count, max(Self.minWindow, all.count >> zoom))
        let back = min(pageBack, all.count - size)
        return Array(all[(all.count - size - back)..<(all.count - back)])
    }

    private var chartPanel: some View {
        let all = monitor.chart
        let pts = visibleChart(all)
        let sent = pts.reduce(UInt64(0)) { $0 + $1.sent }
        let received = pts.reduce(UInt64(0)) { $0 + $1.received }
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                TrafficCapsule(direction: .sent, bytes: sent, label: "sent")
                TrafficCapsule(direction: .received, bytes: received, label: "received")
            }
            TrafficChart(points: pts, bits: bits).frame(height: 96)
            chartControls(all, pts)
        }
        .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 10).background(.bar)
    }

    private func chartControls(_ all: [ChartPoint], _ pts: [ChartPoint]) -> some View {
        let window = min(all.count, max(Self.minWindow, all.count >> zoom))
        let canZoomIn = all.count > Self.minWindow && window / 2 >= Self.minWindow
        let longer = MonitorRange.allCases.firstIndex(of: monitor.range).flatMap { $0 + 1 < MonitorRange.allCases.count ? MonitorRange.allCases[$0 + 1] : nil }
        let maxBack = max(0, all.count - window)
        return HStack(spacing: 6) {
            HStack(spacing: 2) {
                chartButton("minus.magnifyingglass", "Zoom out", disabled: zoom == 0 && longer == nil) {
                    if zoom > 0 {
                        zoom -= 1
                        pageBack = min(pageBack, max(0, all.count - min(all.count, max(Self.minWindow, all.count >> zoom))))
                    } else if let longer {
                        monitor.range = longer
                    }
                }
                chartButton("plus.magnifyingglass", "Zoom in", disabled: !canZoomIn) { zoom += 1 }
            }.padding(.horizontal, 4).background(Theme.panelBackground, in: Capsule())
            HStack(spacing: 2) {
                chartButton("chevron.left", "Earlier", disabled: pageBack >= maxBack) { pageBack = min(maxBack, pageBack + max(1, window / 2)) }
                Text(verbatim: spanText(pts)).font(.callout).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
                chartButton("chevron.right", "Later", disabled: pageBack == 0) { pageBack = max(0, pageBack - max(1, window / 2)) }
            }.padding(.horizontal, 4).background(Theme.panelBackground, in: Capsule())
            HStack(spacing: 2) {
                chartButton("arrow.right.to.line", "Newest", disabled: pageBack == 0) { pageBack = 0 }
                chartButton("binoculars", "Show the whole range", disabled: zoom == 0 && pageBack == 0) {
                    zoom = 0
                    pageBack = 0
                }
            }.padding(.horizontal, 4).background(Theme.panelBackground, in: Capsule())
        }
    }

    private func chartButton(_ symbol: String, _ label: LocalizedStringKey, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 22, height: 24).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(disabled ? Color.secondary.opacity(0.5) : .primary).disabled(disabled).help(label).accessibilityLabel(
                Text(label))
    }

    /// "Last 1 hour, 16 minutes": the time the visible bars cover.
    private func spanText(_ pts: [ChartPoint]) -> String {
        guard let first = pts.first, let last = pts.last else { return monitor.range.title }
        let step = TrafficChart.step(pts)
        let f = DateComponentsFormatter()
        f.unitsStyle = .full
        f.allowedUnits = [.day, .hour, .minute, .second]
        f.maximumUnitCount = 2
        guard let text = f.string(from: max(step, last.date.timeIntervalSince(first.date) + step)) else { return monitor.range.title }
        return tr("Last") + " " + text
    }

    // MARK: connection log

    static let panelWidth: CGFloat = 330

    /// The map or the log, whichever the toolbar chose. The map fills the rest of the window and the inspector floats over its
    /// right side; selecting a row flies the camera to that row's servers.
    @ViewBuilder private func centrePane(_ selected: MonitorRow?) -> some View {
        if centre == .map {
            let places = selected.map { Set(monitor.records(for: $0).compactMap(\.location)) } ?? []
            GeoMapView(
                model: model, highlighted: places, closeUp: selected.map { $0.level != .process } ?? false,
                trailingInset: showInspector ? Self.panelWidth + 16 : 0
            )
            .overlay(alignment: .topTrailing) {
                if showInspector {
                    inspector(selected).frame(width: Self.panelWidth).frame(maxHeight: .infinity)
                        .glassPanel(cornerRadius: 14).padding(8).padding(.bottom, 26)
                }
            }
        } else {
            connectionLog(selected)
        }
    }

    /// Time, process, direction and server for each connection, newest at the top and grouped by day, limited to the selected row.
    private func connectionLog(_ row: MonitorRow?) -> some View {
        let entries = monitor.logEntries(limitTo: row.map { Set($0.flowIDs) })
        let domains = Set(entries.map { MonitorAggregator.domain(of: $0).key }).count
        let days = Self.byDay(entries)
        return VStack(spacing: 0) {
            PaneHeader(
                symbol: "list.bullet.rectangle", title: row.map { String(format: tr("Connections of %@"), $0.title) } ?? tr("All Connections"),
                subtitle: String(format: tr("%d connections to %d domains"), entries.count, domains))
            Divider()
            ScrollViewReader { proxy in
                List {
                    ForEach(days, id: \.day) { group in
                        Section {
                            ForEach(group.items) { c in
                                LogRow(connection: c, showUser: monitor.userScope == .all).id(c.id)
                                    .contextMenu {
                                        Button("Copy Server") {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString("\(c.displayHost):\(c.remotePort.map(String.init) ?? "?")", forType: .string)
                                        }
                                        if c.outcome == .denied {
                                            Button("Allow for 5 Minutes") {
                                                model.verdicts.allowTemporarily(connection: c)
                                                model.simulation.refresh()
                                            }
                                        }
                                    }
                            }
                        } header: {
                            Text(Self.dayTitle(group.day)).font(.headline).foregroundStyle(.primary)
                        }
                    }
                }
                .listStyle(.plain)
                .overlay { if entries.isEmpty { Text("No connections to show.").font(.callout).foregroundStyle(.secondary) } }
                .overlay(alignment: .bottomTrailing) {
                    if let first = entries.first {
                        Button {
                            withAnimation { proxy.scrollTo(first.id, anchor: .top) }
                        } label: {
                            Image(systemName: "arrow.up.to.line").padding(7).background(.regularMaterial, in: Circle())
                        }
                        .buttonStyle(.plain).help("Scroll to the newest entry").accessibilityLabel("Scroll to the newest entry").padding(10)
                    }
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.4))
    }

    private static func byDay(_ entries: [MonitorConnection]) -> [(day: Date, items: [MonitorConnection])] {
        var out: [(day: Date, items: [MonitorConnection])] = []
        let cal = Calendar.current
        for c in entries {
            let d = cal.startOfDay(for: c.lastSeen)
            if let i = out.indices.last, out[i].day == d { out[i].items.append(c) } else { out.append((d, [c])) }
        }
        return out
    }
    private static func dayTitle(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return tr("Today") }
        if cal.isDateInYesterday(day) { return tr("Yesterday") }
        return day.formatted(date: .complete, time: .omitted)
    }

    // MARK: inspector

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        let body = content()
        let isOpen = Binding(get: { !collapsed.contains(title) }, set: { if $0 { collapsed.remove(title) } else { collapsed.insert(title) } })
        return VStack(alignment: .leading, spacing: 8) {
            SectionBar(title: title, expanded: isOpen)
            if isOpen.wrappedValue { VStack(alignment: .leading, spacing: 8) { body }.padding(.horizontal, 6).frame(maxWidth: .infinity, alignment: .leading) }
        }
    }

    @ViewBuilder private func inspector(_ row: MonitorRow?) -> some View {
        let records = monitor.records
        if let row { rowInspector(row) } else if monitor.geo.hasSelection { placeInspector() } else { summaryInspector(records) }
    }

    private func summaryInspector(_ records: [MonitorConnection]) -> some View {
        let t = monitor.totals
        let processes = Set(records.map(\.processPath)).count
        let domains = Set(records.map { MonitorAggregator.domain(of: $0).key }).count
        let topProcesses = Array(MonitorAggregator.rows(records, hierarchy: .process).prefix(3))
        let topDomains = Array(MonitorAggregator.rows(records, hierarchy: .domain).prefix(3))
        let unconfirmed = records.filter { $0.outcome == .unknown }.count
        let incoming = records.filter { $0.direction == .incoming }.count
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                PaneHeader(
                    symbol: "list.bullet", title: tr("Summary"), subtitle: String(format: tr("%d processes, %d domains"), processes, domains), padded: false)
                HStack(spacing: 8) {
                    TrafficCapsule(direction: .sent, bytes: t.sent)
                    TrafficCapsule(direction: .received, bytes: t.received)
                }
                section("Connections") {
                    statLine("xmark.rectangle", "\(t.denied) " + tr("denied"), active: monitor.filter == .denied) {
                        monitor.filter = monitor.filter == .denied ? .all : .denied
                    }
                    statLine("questionmark.square", "\(unconfirmed) " + tr("unconfirmed"), active: false, action: nil)
                    statLine("arrow.down.left.circle", "\(incoming) " + tr("incoming"), active: monitor.filter == .incoming) {
                        monitor.filter = monitor.filter == .incoming ? .all : .incoming
                    }
                    if monitor.hiddenConnections > 0 { statLine("eye.slash", "\(monitor.hiddenConnections) " + tr("hidden"), active: false, action: nil) }
                }
                if !monitor.geo.markers.isEmpty {
                    section("Places") { GeoPlacesList(model: model) }
                }
                section("Statistics") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Top Processes").font(.callout).foregroundStyle(.secondary)
                        if topProcesses.isEmpty { Text("No traffic recorded in this range").font(.callout).foregroundStyle(.secondary) }
                        ForEach(topProcesses) { topRow($0) }
                        Text("Top Domains").font(.callout).foregroundStyle(.secondary).padding(.top, 6)
                        if topDomains.isEmpty { Text("No traffic recorded in this range").font(.callout).foregroundStyle(.secondary) }
                        ForEach(topDomains) { topRow($0) }
                    }
                }
            }.padding(14)
        }
    }

    @ViewBuilder private func statLine(_ symbol: String, _ text: String, active: Bool, action: (() -> Void)?) -> some View {
        let content = HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.secondary).frame(width: 26)
            Text(verbatim: text).font(.title3).monospacedDigit()
            Spacer(minLength: 0)
            if active { Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(Color.accentColor) }
        }.contentShape(Rectangle())
        if let action {
            Button(action: action) { content }.buttonStyle(.plain).accessibilityLabel(Text(verbatim: text)).accessibilityHint(
                tr("Shows only these connections")
            ).accessibilityAddTraits(active ? .isSelected : [])
        } else {
            content.accessibilityElement(children: .combine)
        }
    }

    private func topRow(_ r: MonitorRow) -> some View {
        HStack(spacing: 10) {
            EntityIcon(level: r.level, path: r.subtitle, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(r.title).font(.body).lineLimit(1).truncationMode(.middle)
                Text(verbatim: String(format: tr("%@ down, %@ up"), ByteFormat.string(r.received, bits: bits), ByteFormat.string(r.sent, bits: bits))).font(
                    .callout
                ).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }.accessibilityElement(children: .combine)
    }

    /// The place or places clicked on the map: totals, the details of each and the processes that connected there.
    private func placeInspector() -> some View {
        let geo = monitor.geo
        let chosen = geo.markers.filter { geo.selection.contains($0.id) }
        let sent = chosen.reduce(UInt64(0)) { $0 + $1.bytesOut }
        let received = chosen.reduce(UInt64(0)) { $0 + $1.bytesIn }
        let connections = chosen.reduce(0) { $0 + $1.connections }
        let processes = Array(MonitorAggregator.rows(monitor.records, hierarchy: .process).prefix(5))
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                PaneHeader(
                    symbol: chosen.first?.location.kind == .localNetwork ? "house.fill" : "mappin.and.ellipse",
                    title: chosen.count == 1 ? chosen[0].title : "\(chosen.count) " + tr("places"), subtitle: "\(connections) " + tr("connections"),
                    padded: false)
                HStack(spacing: 8) {
                    TrafficCapsule(direction: .sent, bytes: sent)
                    TrafficCapsule(direction: .received, bytes: received)
                }
                section("Place") {
                    ForEach(chosen) { m in
                        VStack(alignment: .leading, spacing: 4) {
                            if chosen.count > 1 { Text(m.title).font(.callout.bold()).lineLimit(1) }
                            LabeledContent("Connections", value: "\(m.connections)")
                            LabeledContent("Open now", value: "\(m.active)")
                            LabeledContent("Allowed / denied", value: "\(m.allowed) / \(m.denied)")
                            LabeledContent("Last activity", value: m.lastSeen.formatted(date: .abbreviated, time: .standard))
                            if let lat = m.latitude, let lon = m.longitude { LabeledContent("Coordinates", value: String(format: "%.2f, %.2f", lat, lon)) }
                        }
                    }
                }
                section("Top Processes") {
                    if processes.isEmpty { Text("No traffic recorded in this range").font(.callout).foregroundStyle(.secondary) }
                    ForEach(processes) { topRow($0) }
                }
                section("Places") { GeoPlacesList(model: model) }
                Button("Show All Places") { geo.clearSelection() }.buttonStyle(.link)
            }.padding(14)
        }
    }

    private func rowInspector(_ row: MonitorRow) -> some View {
        let records = monitor.records(for: row)
        let shown = records.prefix(50)
        let places = Dictionary(grouping: records.compactMap { GeoMapModel.caption(for: $0.location) }, by: { $0 }).map { ($0.key, $0.value.count) }.sorted {
            $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0
        }
        // The app, also for an "App via helper" row (whose subtitle is the helper).
        let processPath = Set(records.map(\.processPath)).count == 1 ? records.first?.processPath : (row.level == .process ? row.subtitle : nil)
        let signed = row.via ?? processPath
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    EntityIcon(level: row.level, path: row.subtitle, size: 34)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.title).font(.title3.bold()).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                        Text("\(row.connections) connection(s)").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    TrafficCapsule(direction: .sent, bytes: row.sent)
                    TrafficCapsule(direction: .received, bytes: row.received)
                }
                if row.level == .process, let path = processPath ?? row.subtitle {
                    section("Process") { ProcessFacts(path: path, via: row.via, userIDs: Set(records.compactMap(\.userID))) }
                } else {
                    section("Server") {
                        let addresses = Array(Set(records.map(\.remoteAddress))).sorted()
                        let ports = Array(Set(records.compactMap(\.remotePort))).sorted()
                        Fact("Name", row.title)
                        if !addresses.isEmpty {
                            Fact(
                                addresses.count == 1 ? "Address" : "Addresses",
                                addresses.prefix(6).joined(separator: "\n") + (addresses.count > 6 ? "\n…" : "")
                            )
                        }
                        if !ports.isEmpty { Fact(ports.count == 1 ? "Port" : "Ports", ports.prefix(12).map(String.init).joined(separator: ", ")) }
                        if let processPath { Fact("Process", processPath) }
                        if let via = row.via { Fact("Via", via) }
                    }
                }
                section("Rules") { rulesSection(row, records: records, processPath: processPath) }
                if let signed { section("Code Signature") { CodeSignatureFacts(path: signed) } }
                section("Connection Details") {
                    Fact("Allowed / denied", "\(row.allowed) / \(row.denied)")
                    if let last = row.lastActivity { Fact("Last activity", last.formatted(date: .abbreviated, time: .standard)) }
                    ForEach(Array(shown)) { r in
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(r.displayHost):\(r.remotePort.map(String.init) ?? "?")").font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                            Text(
                                """
                                \([r.transport?.uppercased(), r.direction?.rawValue, r.outcome.rawValue].compactMap { $0 }.joined(separator: " · ")) · \
                                \(r.lastSeen.formatted(date: .omitted, time: .shortened))
                                """
                            ).font(.caption).foregroundStyle(r.outcome == .denied ? Theme.deny : .secondary)
                            if r.host == nil, let a = r.assertedHostname { Text("App claims \(a) (unverified)").font(.caption).foregroundStyle(.orange) }
                        }.padding(.top, 2)
                    }
                    if records.count > shown.count {
                        Text("\(records.count - shown.count) more in the connection log.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                section("Geographic Information") {
                    if places.isEmpty { Text("No location known for these servers.").font(.caption).foregroundStyle(.secondary) }
                    ForEach(places.prefix(8), id: \.0) { place, count in
                        HStack {
                            Label(place, systemImage: "mappin").font(.callout).lineLimit(1)
                            Spacer(minLength: 4)
                            Text("\(count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
                Divider()
                Button("Hide Identifying Details…", role: .destructive) { monitor.pendingHide = row }.disabled(monitor.busy)
                Text("Hiding removes details from current history and keeps only aggregate traffic.").font(.caption).foregroundStyle(.secondary)
                Button("Show Summary") { selection = nil }.buttonStyle(.link)
            }.padding(14)
        }
    }

    /// The rules that decided these connections and the rules written for this program, each with a verdict dot, then the
    /// allow and deny menus.
    @ViewBuilder private func rulesSection(_ row: MonitorRow, records: [MonitorConnection], processPath: String?) -> some View {
        let deciding = Set(records.compactMap(\.ruleID))
        let rules = model.store.rules.filter { r in
            deciding.contains(r.id)
                || (processPath != nil && r.process?.path == processPath && (row.via == nil || r.helper == nil || r.helper?.path == row.via))
        }
        let missing = deciding.subtracting(rules.map(\.id))
        if rules.isEmpty && missing.isEmpty { Text("No rules for these connections").font(.callout).foregroundStyle(.secondary) }
        ForEach(rules.prefix(12), id: \.id) { r in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle().fill(r.action.tint).frame(width: 8, height: 8)
                Text(verbatim: RuleSummary.describe(r)).font(.callout).lineLimit(2).opacity(r.enabled == false ? 0.5 : 1)
            }
        }
        ForEach(Array(missing).sorted(), id: \.self) { id in Text("Rule \(id.prefix(8)) (no longer present)").font(.caption).foregroundStyle(.secondary) }
        HStack {
            Menu("Allow") { ForEach(VerdictDuration.allCases) { d in Button(d.title) { apply(.allow, row, d) } } }
            Menu("Deny") { ForEach(VerdictDuration.allCases) { d in Button(d.title) { apply(.deny, row, d) } } }
            Button("Show Rules") {
                model.showRules(for: row.title)
                openWindow(id: "main")
            }.buttonStyle(.link)
        }.fixedSize()
    }
}

/// A label and its value on two columns, as in the reference's inspector ("Path:  /Applications/…").
struct Fact: View {
    let label: String, value: String
    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: tr(label) + ":").font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(width: 96, alignment: .trailing)
            Text(verbatim: value).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(
                maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Path, code identifier and user of a program. The signature is read off the main thread.
private struct ProcessFacts: View {
    let path: String
    var via: String?
    let userIDs: Set<UInt32>
    @State private var signature: CodeSignatureInfo?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Fact("Path", path)
            if let via { Fact("Via", via) }
            if let id = signature?.identifier { Fact("Code ID", [signature?.teamIdentifier, id].compactMap { $0 }.joined(separator: "\n")) }
            Fact("User", userIDs.isEmpty ? NSUserName() : userIDs.sorted().map { CodeSignatureInfo.userName($0) }.joined(separator: ", "))
        }
        .task(id: path) { signature = await CodeSignatureInfo.load(path: path) }
    }
}

/// Who signed a program, from its signature on disk.
struct CodeSignatureFacts: View {
    let path: String
    @State private var signature: CodeSignatureInfo?
    @State private var loaded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let s = signature {
                Fact("Signed by", s.signerDescription)
                if let team = s.teamIdentifier { Fact("Team", team) }
                if let id = s.identifier { Fact("Identifier", id) }
            } else if loaded {
                Text("The program is not on this Mac, so its signature cannot be read.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: path) {
            signature = await CodeSignatureInfo.load(path: path)
            loaded = true
        }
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
        case .all: tr("All")
        }
    }
}

/// Search field with the incoming and denied filters and the time-range button, as one rounded bar.
private struct FilterBar: View {
    @Bindable var monitor: MonitorModel
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search", text: $monitor.search).textFieldStyle(.plain).accessibilityLabel("Search connections")
            if !monitor.search.isEmpty {
                Button {
                    monitor.search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain).help("Clear search").accessibilityLabel("Clear search")
            }
            Divider().frame(height: 16)
            toggle("arrow.down.left", "Only show incoming connections", on: monitor.filter == .incoming) {
                monitor.filter = monitor.filter == .incoming ? .all : .incoming
            }
            toggle("xmark.rectangle", "Only show denied connections", on: monitor.filter == .denied) {
                monitor.filter = monitor.filter == .denied ? .all : .denied
            }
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
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.quaternary.opacity(0.6), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.2)))
        .padding(.horizontal, 12).padding(.vertical, 10)
    }
    private func toggle(_ symbol: String, _ help: LocalizedStringKey, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).frame(width: 26, height: 22)
                .foregroundStyle(on ? Color.white : .secondary).background(on ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(Text(help)).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// App icon for a process, or a tinted symbol tile for a domain, host or address.
private struct EntityIcon: View {
    let level: MonitorLevel
    let path: String?
    var size: CGFloat = 26
    var body: some View {
        if level == .process, let path, let image = IconCache.icon(forExecutable: path) {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            Image(systemName: symbol).font(.system(size: size * 0.5, weight: .medium)).foregroundStyle(.white)
                .frame(width: size, height: size).background(tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.24))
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
    /// The icon of the application that contains the executable; nil when the file does not exist on this Mac.
    static func icon(forExecutable path: String) -> NSImage? {
        if let hit = cache[path] { return hit }
        var target = path
        if let r = path.range(of: ".app/") { target = String(path[..<r.upperBound].dropLast()) }
        let image = FileManager.default.fileExists(atPath: target) ? NSWorkspace.shared.icon(forFile: target) : nil
        cache[path] = .some(image)
        return image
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
        .frame(width: 48, height: 16).clipShape(RoundedRectangle(cornerRadius: 3))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Sent \(ByteFormat.string(totalSent, bits: bits)), received \(ByteFormat.string(totalReceived, bits: bits))"))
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
    /// The map is following this row: a binoculars mark after the name, as in the reference.
    var onMap = false
    let toggle: () -> Void
    let verdict: (Bool) -> Void
    static let indent: CGFloat = 16
    private var expandable: Bool { row.children?.isEmpty == false }
    /// What happened at the time: all allowed, all denied, or mixed (neither half lit).
    private var allowed: Bool? { row.denied == 0 && row.allowed > 0 ? true : row.allowed == 0 && row.denied > 0 ? false : nil }
    var body: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: CGFloat(depth) * Self.indent, height: 1)
            Button(action: toggle) {
                Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.secondary).rotationEffect(.degrees(expanded ? 90 : 0)).frame(
                    width: 12, height: 20
                ).contentShape(Rectangle())
            }.buttonStyle(.plain).opacity(expandable ? 1 : 0).disabled(!expandable).accessibilityLabel(expanded ? "Collapse" : "Expand")
            EntityIcon(level: row.level, path: row.subtitle, size: depth == 0 ? 20 : 16)
            HStack(spacing: 4) {
                Text(row.title).font(.system(size: depth == 0 ? 13.5 : 12.5, weight: depth == 0 ? .semibold : .regular)).lineLimit(1).truncationMode(.middle)
                if row.connections > 1 { Text("(\(row.connections))").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if onMap {
                    Image(systemName: "binoculars.fill").font(.caption).foregroundStyle(.secondary).help("The map shows where these connections went")
                        .accessibilityLabel("Shown on the map")
                }
            }
            Spacer(minLength: 6)
            ActivityStrip(sent: row.activitySent, received: row.activityReceived, peak: peak, totalSent: row.sent, totalReceived: row.received, bits: bits)
            AllowDenyChip(allowed: allowed, onChange: verdict)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(allowed == true ? "Allowed" : allowed == false ? "Denied" : "Mixed outcomes")
                .accessibilityAction(named: "Allow Permanently") { verdict(true) }
                .accessibilityAction(named: "Deny Permanently") { verdict(false) }
                .help("Allow or deny permanently")
        }
        .frame(height: 24)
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
                Color.gray.gradient, in: RoundedRectangle(cornerRadius: 5))
            Text("Hidden Connections").font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
            if connections > 0 { Text("(\(connections))").font(.caption).foregroundStyle(.secondary) }
            Spacer(minLength: 6)
            Text(ByteFormat.string(sent + received, bits: bits)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(height: 24).accessibilityElement(children: .combine)
    }
}

/// The header card of the log and the inspector: icon, bold title and a gray detail line.
private struct PaneHeader: View {
    let symbol: String
    let title: String
    let subtitle: String
    var padded = true
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 24, weight: .regular)).foregroundStyle(.secondary).frame(width: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title).font(.title2.weight(.bold)).lineLimit(1).truncationMode(.middle)
                Text(verbatim: subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, padded ? 14 : 0).padding(.vertical, padded ? 10 : 0).accessibilityElement(children: .combine)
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
            if showUser, let u = c.userID { Text("uid \(u)").font(.caption2).foregroundStyle(.secondary) }
            Image(systemName: c.direction == .incoming ? "arrow.down.left" : "arrow.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text("\(c.displayHost):\(c.remotePort.map(String.init) ?? "?")").lineLimit(1).truncationMode(.middle).layoutPriority(1)
            Spacer(minLength: 4)
            if let place = GeoMapModel.caption(for: c.location) { Text(place).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail) }
            if c.outcome == .denied { PillBadge(text: tr("denied"), tint: Theme.deny) }
        }
        .foregroundStyle(tint).accessibilityElement(children: .combine)
    }
}

/// Bars up for sent, bars down for received, around one center line.
private struct TrafficChart: View {
    let points: [ChartPoint]
    let bits: Bool
    /// The width of one bucket: the smallest gap between neighbouring points.
    static func step(_ pts: [ChartPoint]) -> TimeInterval {
        let gaps = zip(pts, pts.dropFirst()).map { $1.date.timeIntervalSince($0.date) }.filter { $0 > 0 }
        return gaps.min() ?? 60
    }
    var body: some View {
        if points.isEmpty {
            Text("No traffic recorded in this range").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: 8))
        } else {
            let step = Self.step(points)
            let top = max(1, Double(points.map { max($0.sent, $0.received) }.max() ?? 1)) * 1.1
            let span = (points.last?.date.timeIntervalSince(points.first?.date ?? .now) ?? 0) + step
            Chart(points) { p in
                BarMark(xStart: .value("Time", p.date), xEnd: .value("Time", p.date.addingTimeInterval(step * 0.8)), y: .value("Sent", Double(p.sent)))
                    .foregroundStyle(Theme.sent)
                BarMark(xStart: .value("Time", p.date), xEnd: .value("Time", p.date.addingTimeInterval(step * 0.8)), y: .value("Received", -Double(p.received)))
                    .foregroundStyle(Theme.received)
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
            .accessibilityLabel("Traffic chart")
            .accessibilityValue(
                Text(
                    """
                    Sent \(ByteFormat.string(points.reduce(0) { $0 + $1.sent }, bits: bits)), received \
                    \(ByteFormat.string(points.reduce(0) { $0 + $1.received }, bits: bits))
                    """
                ))
        }
    }
}

/// Fills a local history store with made-up connections so the monitor can be explored without the service.
@MainActor enum DemoHistory {
    static func install(in model: AppModel) async {
        do {
            let store = try ConnectionHistoryStore()
            let now = model.clock.now()
            let apps = ["/Applications/Example.app/Contents/MacOS/Example", "/usr/bin/curl", "/System/Library/example-daemon"]
            let hosts = [["api.example.com", "cdn.example.com"], ["example.org"], ["tracker.example.net", "ads.example.net"]]
            var seq: UInt64 = 1
            for (i, app) in apps.enumerated() {
                for (j, host) in hosts[i].enumerated() {
                    let id = UUID().uuidString
                    let verdict: HistoricalVerdict = host.contains("tracker") || host.contains("ads") ? .denied : .allowed
                    try await store.open(
                        ConnectionDescriptor(
                            flowID: id, userID: 501, processInstanceID: "demo-\(i)", executablePath: app, remoteAddress: "203.0.113.\(10 + i * 4 + j)",
                            remotePort: 443, verifiedHostnames: [host],
                            startedAt: now.addingTimeInterval(-Double(verdict == .denied ? 90 + j * 40 : 280 + j * 20)), historicalVerdict: verdict), now: now)
                    if verdict == .allowed {
                        for step in 1...4 {
                            try await store.observe(
                                flowID: id, userID: 501,
                                TrafficObservation(
                                    sequence: seq, observedAt: now.addingTimeInterval(-Double(270 - step * 60)), sent: UInt64(step * 4_000 * (i + 1)),
                                    received: UInt64(step * 90_000 * (j + 1))), now: now)
                            seq += 1
                        }
                    }
                }
            }
            model.monitor.source = StoreHistorySource(store: store, uid: 501, clock: model.clock)
            await model.monitor.refresh()
        } catch { model.notice = "Demonstration history failed: \(error)" }
    }
}
