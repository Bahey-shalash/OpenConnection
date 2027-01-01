import SwiftUI
import UniformTypeIdentifiers
import PolicyCore

/// Every place programs connected to (`DestinationLog`, read from the service's list): review it, then block a server for every
/// program, block it for one program, or allow it in a profile. Whether a row is blocked is worked out from today's rules
/// (`DestinationsScreenModel`, which also keeps what is typed and picked). The view renders rows.
struct DestinationsView: View {
    @Environment(DestinationsScreenModel.self) private var screen
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @State private var pointerOnList = false
    @FocusState private var searching: Bool
    /// Order, widths and which columns show are kept from one start to the next.
    @AppStorage("history.columns") private var columns = TableColumnCustomization<DestinationRow>()

    private var log: DestinationLog { screen.log }
    private var state: DestinationsScreenState { screen.state }

    // MARK: body

    var body: some View {
        @Bindable var screen = screen
        let all = screen.everything
        let rows = screen.shown
        // Nothing moves while the pointer is on the list or a listed row is picked.
        let holding = pointerOnList || !screen.shownSelection.isEmpty
        VStack(spacing: 8) {
            controlBar(all: all, shown: rows.count)
            if let problem = log.lastError { Banner(text: problem).transition(.strip) }
            if log.isCut {
                Text(verbatim: tr("Only the %lld entries seen last are listed here, and only those are exported.", DestinationLog.maximumRecords))
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            if all.rows.isEmpty { nothingRecorded.frame(maxWidth: .infinity, maxHeight: .infinity) } else { table(rows) }
        }
        .motion(.standard, value: log.lastError)
        .padding([.horizontal, .top], Theme.Spacing.pt12)
        .frame(maxHeight: .infinity, alignment: .top)
        .navigationTitle(tr("History"))
        // The count line once, in the title bar, instead of a second title card under it.
        .navigationSubtitle(screen.subtitle(servers: all.siteCount, programs: all.programCount))
        .whileSeen({ screen.screenAppeared() }, stop: { screen.screenDisappeared() })
        .onDisappear {
            pointerOnList = false
            screen.state.hold(nil)
        }
        .onChange(of: holding, initial: true) { _, holds in screen.state.hold(holds ? rows : nil) }
        .onChange(of: state.arrangement) { if holding { screen.state.hold(screen.shown) } }
        .searchable(text: $screen.state.search, placement: .toolbar, prompt: Text("Search apps, sites and countries"))
        .searchFocused($searching).findShortcut($searching)
        .toolbar { toolbar }
        .inspector(isPresented: $screen.showsInspector) { inspector.inspectorColumnWidth(min: 260, ideal: 300, max: 460) }
        .errorAlert($screen.state.error)
        // Not before the rows are here, or the copy would be empty.
        .onChange(of: screen.wantsExport && !log.isOnItsWay, initial: true) { _, wanted in
            guard wanted else { return }
            screen.wantsExport = false
            exportCopy()
        }
        .task(id: screen.statusToken) { await screen.keepStatusesFresh { if screen.state.isNews($0) { screen.state.receive(statuses: $0) } } }
    }

    // MARK: filters

    /// On two lines beside the inspector in a small window.
    private func controlBar(all: DestinationTotals, shown: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                outcomeFilter
                menus(all: all, shown: shown)
            }
            VStack(alignment: .leading, spacing: 8) {
                outcomeFilter
                HStack(spacing: 10) { menus(all: all, shown: shown) }
            }
        }
    }
    private var outcomeFilter: some View {
        SegmentedChoice("Show", selection: Bindable(screen).state.statusFilter, options: DestinationStatusFilter.allCases.map { ($0, $0.title) })
            .fixedSize()
    }
    @ViewBuilder private func menus(all: DestinationTotals, shown: Int) -> some View {
        Menu {
            Button("All Apps") { screen.state.programFilter = nil }
            Divider()
            ForEach(all.programs, id: \.key) { path, name in Button(name) { screen.state.programFilter = path } }
        } label: {
            Label(state.programFilter.map(AppName.of) ?? tr("All Apps"), systemImage: "app")
        }
        .fixedSize().help("Show only one app")
        Menu {
            Button("All Countries") { screen.state.countryFilter = nil }
            Divider()
            ForEach(all.countries, id: \.self) { code in
                Button(DestinationsScreenModel.flag(code) + DestinationsScreenModel.countryName(code)) { screen.state.countryFilter = code }
            }
        } label: {
            Label(state.countryFilter.map(DestinationsScreenModel.countryName) ?? tr("All Countries"), systemImage: "globe")
        }
        .fixedSize().help("Show only one country")
        Picker("Last Seen", selection: Bindable(screen).state.timeFilter) {
            ForEach(DestinationTimeFilter.allCases) { Text(verbatim: $0.title).tag($0) }
        }
        .labelsHidden().fixedSize().help("Show only sites reached in this time")
        Spacer(minLength: 8)
        if state.filtersActive {
            Text(verbatim: String(format: tr("%d shown"), shown)).lineLimit(1).font(.callout).foregroundStyle(.secondary)
            Button("Reset Filters") { screen.state.resetFilters() }.controlSize(.small)
        }
    }

    // MARK: table

    private func table(_ rows: [DestinationRow]) -> some View {
        GeometryReader { box in columnsAndRows(rows, room: box.size.width) }.accessibilityLabel("Sites")
            .contextMenu(forSelectionType: String.self) { ids in
                actionMenu(records: DestinationsScreenModel.picked(ids, of: screen.shown))
            } primaryAction: { _ in
                Motion.run(.standard) { screen.showsInspector = true }
            }
            .onCopyCommand {
                let lines = DestinationsScreenModel.serverLines(screen.shownSelection)
                return lines.isEmpty ? [] : [NSItemProvider(object: lines.joined(separator: "\n") as NSString)]
            }
            .onHover { pointerOnList = $0 }
            .replaced(when: rows.isEmpty) { nothingFound }
    }
    /// The columns the person has chosen: the usual ones, and the two that start hidden.
    private var chosenColumns: Set<String> {
        let hidden: Set = ["blocked", "firstSeen"]
        return Set(HistoryColumns.opening.keys.filter { columns[visibility: $0] == .visible || columns[visibility: $0] != .hidden && !hidden.contains($0) })
    }
    private func columnsAndRows(_ rows: [DestinationRow], room: Double) -> some View {
        @Bindable var screen = screen
        let chosen = chosenColumns
        let leftOut = HistoryColumns.leftOut(of: chosen, room: room)
        let place = HistoryColumns.place(shown: chosen.subtracting(leftOut), room: room)
        let fitting = Binding(
            get: { HistoryColumns.fitting(columns, shown: chosen.subtracting(leftOut), room: room) }, set: { columns = $0 })
        return Table(of: DestinationRow.self, selection: $screen.selection, sortOrder: $screen.state.sortOrder, columnCustomization: fitting) {
            // The columns whose text has a known length take what it needs and no more, so that the rest goes to the names. Each `ideal`
            // is in `HistoryColumns` too: a table does not make its columns narrower than that when it opens.
            TableColumn("") { row in verdict(row.record.lastOutcome) }.width(18).customizationID("verdict")
            TableColumn("App", value: \.program) { row in app(row) }.width(min: 80, ideal: 86).customizationID("app")
            TableColumn("Site", value: \.server) { row in Text(verbatim: row.server).lineLimit(1).truncationMode(.middle).help(row.server) }.width(
                min: 100, ideal: 108
            ).customizationID("site")
            TableColumn("Location", value: \.place) { row in location(row) }.width(min: place, ideal: place, max: HistoryColumns.widestPlace)
                .customizationID("location")
            if !leftOut.contains("connections") {
                TableColumn("Connections", value: \.connections) { row in Text(value: row.connections.formatted(), of: "Connections").monospacedDigit() }.width(
                    min: 96, ideal: 96, max: 100
                ).customizationID("connections")
            }
            TableColumn("Blocked", value: \.denied) { row in
                Text(value: row.denied.formatted(), of: "Blocked").monospacedDigit().foregroundStyle(row.denied > 0 ? Theme.deny : .secondary)
            }.width(min: 44, ideal: 56, max: 80).customizationID("blocked").defaultVisibility(.hidden)
            if !leftOut.contains("data") {
                TableColumn("Data", value: \.data) { row in traffic(row) }.width(min: 148, ideal: 148, max: 152).customizationID("data")
            }
            if !leftOut.contains("firstSeen") {
                TableColumn("First seen", value: \.firstSeen) { row in moment(row.firstSeen) }.width(min: 114, ideal: 114, max: 118)
                    .customizationID("firstSeen").defaultVisibility(.hidden)
            }
            if !leftOut.contains("lastSeen") {
                TableColumn("Last seen", value: \.lastSeen) { row in moment(row.lastSeen) }.width(min: 114, ideal: 114, max: 118).customizationID("lastSeen")
            }
            TableColumn("Your Rules", value: \.statusRank) { row in statusLabel(row.status).help(row.status?.detail ?? "") }.width(min: 78, ideal: 78, max: 82)
                .customizationID("rules")
        } rows: {
            draggable(rows)
        }
    }
    private func app(_ row: DestinationRow) -> some View {
        HStack(spacing: 6) {
            AppIcon(path: row.record.processPath, size: 18)
            Text(verbatim: row.program).lineLimit(1)
        }.help(row.record.processPath)
    }
    private func moment(_ date: Date) -> some View {
        Text(verbatim: Self.short(date)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
    }
    private func location(_ row: DestinationRow) -> some View {
        Text(verbatim: row.record.country.map { DestinationsScreenModel.flag($0) }.map { $0 + row.place } ?? row.place).lineLimit(1).help(
            Text(verbatim: row.place)
        )
        .foregroundStyle(.secondary)
        // Without the flag, which would be read as another name of the country.
        .accessibilityLabel(Text(verbatim: row.record.country?.isEmpty == false ? row.place : tr("Unknown Location")))
    }
    private func traffic(_ row: DestinationRow) -> some View {
        let (r, isUnknown) = (row.record, row.record.isAmountUnknown)
        return Text(verbatim: isUnknown ? "–" : "↑ " + bytes(r.bytesSent) + "  ↓ " + bytes(r.bytesReceived)).font(.callout.monospacedDigit()).lineLimit(1)
            .foregroundStyle(.secondary)
            .accessibilityLabel(
                Text(verbatim: isUnknown ? tr("Amount not known") : tr("Sent %@, received %@", bytes(r.bytesSent), bytes(r.bytesReceived)))
            )
            .help(Text(verbatim: isUnknown ? tr("macOS did not say how much this was. It often leaves that out for very short connections.") : ""))
    }
    /// A site can be dragged onto a page that blocks or allows sites.
    private func draggable(_ rows: [DestinationRow]) -> some TableRowContent<DestinationRow> {
        ForEach(rows) { row in
            TableRow(row).itemProvider {
                let provider = NSItemProvider()
                provider.register(Carried.site(row.server))
                return provider
            }
        }
    }
    /// A search and a filter each say what can be changed to see something again.
    @ViewBuilder private var nothingFound: some View {
        if state.filtersActive {
            ContentUnavailableView {
                Label("Nothing matches these filters", systemImage: "line.3.horizontal.decrease.circle")
            } actions: {
                Button("Reset Filters") { screen.state.resetFilters() }
            }
        } else {
            ContentUnavailableView.search(text: state.search)
        }
    }
    private func bytes(_ n: UInt64) -> String { Theme.bytes(n) }
    private static func short(_ date: Date) -> String { date.formatted(.dateTime.day().month(.abbreviated).hour().minute()) }

    @ViewBuilder private func verdict(_ outcome: MonitorOutcome) -> some View {
        switch outcome {
        case .allowed: VerdictGlyph(action: .allow, size: 14).accessibilityLabel(Text("Allowed"))
        case .denied: VerdictGlyph(action: .deny, size: 14).accessibilityLabel(Text("Blocked"))
        case .unknown:
            Image(systemName: "circle.lefthalf.filled").font(.system(size: Theme.FontSize.pt14)).foregroundStyle(Theme.denyFill)
                .accessibilityLabel(Text("Some allowed, some blocked")).help("Some allowed, some blocked")
        }
    }
    @ViewBuilder private func statusLabel(_ status: DestinationStatus?) -> some View {
        switch status?.kind {
        case .blocked?:
            Label {
                Text(verbatim: status?.title ?? "")
            } icon: {
                Image(systemName: "nosign")
            }.foregroundStyle(Theme.denyFill).lineLimit(1)
        case .allowed?:
            Label {
                Text(verbatim: status?.title ?? "")
            } icon: {
                Image(systemName: "checkmark")
            }.foregroundStyle(Theme.allow).lineLimit(1)
        case .unknown?: Text(verbatim: tr("No rule")).foregroundStyle(.secondary).lineLimit(1)
        case nil: Text(verbatim: "…").foregroundStyle(.tertiary)
        }
    }

    // MARK: empty state

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No sites recorded yet", systemImage: "list.bullet.rectangle")
        } description: {
            let recording = settingsStore.settings.monitor.recordHistory
            Text(
                verbatim: tr(
                    """
                    Every site your apps connect to appears here: when, how often, how much data, and whether it was allowed. Pick one to \
                    block or allow it. The list stays on this Mac.
                    """
                )
                    + (recording ? "" : "\n\n" + tr("Recording is off right now.")))
        } actions: {
            if !settingsStore.settings.monitor.recordHistory {
                Button("Turn On Recording") { settingsStore.settings.monitor.recordHistory = true }.changesSettings()
            }
        }
    }

    /// Nothing while the list is on its way: the words would be wrong, and gone a moment later.
    @ViewBuilder private var nothingRecorded: some View { if log.isOnItsWay { Color.clear } else { emptyState } }

    // MARK: toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button {
                exportCopy()
            } label: {
                Label("Export Copy…", systemImage: "square.and.arrow.up")
            }.disabled(log.records.isEmpty).help("Save a copy of the rows shown as a CSV file")
            InspectorToggle(isShown: Bindable(screen).showsInspector)
        }
    }
    private func exportCopy() {
        let rows = screen.shown.map(\.record)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "OpenConnection " + tr("History") + ".csv"
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            take(screen.export(rows, to: url), changesRules: false)
        }
    }

    // MARK: actions

    /// Keeps what went wrong and, when an action changed the rules, re-reads the statuses at once.
    private func take(_ outcome: DestinationActionOutcome, changesRules: Bool = true) {
        screen.state.receive(outcome)
        if outcome.succeeded, changesRules { Task { screen.state.receive(statuses: await screen.evaluateStatuses()) } }
    }
    private func blockForEveryApp(_ records: [DestinationRecord]) { take(screen.blockForEveryApp(records)) }
    private func blockForProgram(_ records: [DestinationRecord]) { take(screen.blockForProgram(records)) }
    private func allow(_ records: [DestinationRecord], profile: Profile?) { take(screen.allow(records, profile: profile)) }
    private func showInMonitor(_ r: DestinationRecord) { screen.showInMonitor(r) }
    private func copy(_ lines: [String]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    /// The menu a site has everywhere, with what only History offers below it.
    @ViewBuilder private func actionMenu(records: [DestinationRecord]) -> some View {
        if !records.isEmpty {
            let targets = records.map {
                SiteTarget(
                    host: $0.destination, app: $0.processPath, ruleID: state.statuses[$0.key]?.ruleID ?? $0.lastRuleID,
                    connections: RuleRepository.connections(of: $0, at: repository.now))
            }
            SiteMenu(targets, on: .destinations) {
                Divider()
                if records.count == 1 { Button("Show Connections") { screen.showConnections(records[0], toThisSiteOnly: true) } }
                Menu("Allow in Profile") {
                    Button("All Profiles") { allow(records, profile: nil) }
                    if !repository.profiles.isEmpty { Divider() }
                    ForEach(repository.shownProfiles, id: \.id) { p in Button(p.name) { allow(records, profile: p) } }
                }.disabled(settingsStore.editingLocked)
                Button("Copy App and Site") { copy(DestinationsScreenModel.programAndServerLines(records)) }
                Button("Copy Address") { copy(DestinationsScreenModel.addressLines(records)) }.disabled(records.allSatisfy(\.addresses.isEmpty))
            }
        }
    }

    // MARK: inspector

    @ViewBuilder private var inspector: some View {
        let chosen = screen.shownSelection
        if chosen.isEmpty {
            InfoPanel(
                title: "History", symbol: "list.bullet.rectangle",
                text:
                    """
                    Pick a row to see its details and decide about it. Block for Every App puts the site in Sites You Blocked. \
                    Allow in Profile lets one app reach it, even if a blocklist names it.
                    """
            )
        } else if chosen.count > 1 {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: String(format: tr("%d sites selected"), chosen.count)).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    actionButtons(chosen)
                }.padding(Theme.Spacing.pt16).frame(maxWidth: .infinity, alignment: .leading)
            }.alive()
        } else if let r = chosen.first {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        AppIcon(path: r.processPath, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: AppName.of(r.processPath)).font(.title3.weight(.semibold)).lineLimit(1).accessibilityAddTraits(.isHeader)
                            Text(verbatim: r.destination).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                        }
                    }
                    if state.statusesReady {
                        statusLabel(state.status(of: r)).font(.callout.weight(.medium))
                        if let d = state.statuses[r.key], d.kind != .unknown {
                            Text(verbatim: d.detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    actionButtons([r])
                    Divider()
                    RuleFactsGrid(facts: screen.facts(r))
                }.padding(Theme.Spacing.pt16).frame(maxWidth: .infinity, alignment: .leading)
            }.alive()
        }
    }
    private func actionButtons(_ records: [DestinationRecord]) -> some View {
        let editable = !settingsStore.editingLocked
        return VStack(alignment: .leading, spacing: 6) {
            FittingRow {
                Button {
                    blockForEveryApp(records)
                } label: {
                    Label("Block for Every App", systemImage: "nosign")
                }.disabled(!editable)
                Button {
                    blockForProgram(records)
                } label: {
                    Label("Block for This App", systemImage: "app.badge.checkmark")
                }.disabled(!editable)
            }
            .labelStyle(.titleAndIcon).controlSize(.small)
            FittingRow {
                Menu {
                    Button("All Profiles") { allow(records, profile: nil) }
                    if !repository.profiles.isEmpty { Divider() }
                    ForEach(repository.shownProfiles, id: \.id) { p in Button(p.name) { allow(records, profile: p) } }
                } label: {
                    Label("Allow in Profile", systemImage: "checkmark.circle")
                }.fixedSize().disabled(!editable)
                if records.count == 1 {
                    Button {
                        showInMonitor(records[0])
                    } label: {
                        Label("Show on the Map", systemImage: "chart.xyaxis.line")
                    }
                }
            }.controlSize(.small)
            if records.count == 1 { connectionButtons(records[0]) }
            FittingRow {
                Button {
                    copy(DestinationsScreenModel.serverLines(records))
                } label: {
                    Label("Copy Name", systemImage: "doc.on.doc")
                }
                Button {
                    copy(DestinationsScreenModel.addressLines(records))
                } label: {
                    Label("Copy Address", systemImage: "number")
                }.disabled(records.allSatisfy(\.addresses.isEmpty))
            }.controlSize(.small)
            if !editable { Note("Rule editing is turned off in Security settings.") }
        }
    }
    /// The single connections, with their times: who it talked to last night.
    private func connectionButtons(_ record: DestinationRecord) -> some View {
        FittingRow {
            Button {
                screen.showConnections(record, toThisSiteOnly: true)
            } label: {
                Label("Show Connections", systemImage: "list.bullet.rectangle")
            }
            Button {
                screen.showConnections(record, toThisSiteOnly: false)
            } label: {
                Label("All Connections of This App", systemImage: "app")
            }
        }.labelStyle(.titleAndIcon).controlSize(.small)
    }
}
