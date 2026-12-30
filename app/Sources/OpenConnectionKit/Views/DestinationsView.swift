import SwiftUI
import UniformTypeIdentifiers
import PolicyCore

/// Every place programs connected to (`DestinationLog`, written to destinations.csv): review it, then block a server for every
/// program, block it for one program, or allow it in a profile. Whether a row is blocked is worked out from today's rules
/// (`DestinationsScreenModel`, which also keeps what is typed and picked). The view renders rows.
struct DestinationsView: View {
    @Environment(DestinationsScreenModel.self) private var screen
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @State private var pointerOnList = false
    @FocusState private var searching: Bool
    @State private var confirmClear = false
    @State private var columns = TableColumnCustomization<DestinationRow>()

    private var log: DestinationLog { screen.log }
    private var state: DestinationsScreenState { screen.state }
    private var listedRows: [DestinationRow] { state.visible(state.rows(of: log.records), now: repository.now) }
    private var selectedRecords: [DestinationRecord] { screen.listedSelection(listedRows) }

    // MARK: body

    var body: some View {
        @Bindable var screen = screen
        let all = state.rows(of: log.records)
        let rows = state.visible(all, now: repository.now)
        // Nothing moves while the pointer is on the list or a listed row is picked. Asked of the rows at hand: making them again means going
        // through every recorded place.
        let holding = pointerOnList || !screen.listedSelection(rows).isEmpty
        VStack(spacing: 8) {
            controlBar(all: all, shown: rows.count)
            if let problem = log.lastError { Banner(text: problem).transition(.strip) }
            if all.isEmpty { emptyState.frame(maxWidth: .infinity, maxHeight: .infinity) } else { table(rows) }
        }
        .motion(.standard, value: log.lastError)
        .padding([.horizontal, .top], Theme.Spacing.pt12)
        .frame(maxHeight: .infinity, alignment: .top)
        .navigationTitle(tr("History"))
        // The count line once, in the title bar, instead of a second title card under it.
        .navigationSubtitle(screen.subtitle(servers: all.count, programs: Set(all.map(\.record.processPath)).count))
        .whileSeen({ screen.screenAppeared() }, stop: { screen.screenDisappeared() })
        .onDisappear {
            pointerOnList = false
            screen.state.hold(nil)
        }
        .onChange(of: holding, initial: true) { _, holds in screen.state.hold(holds ? rows : nil) }
        .onChange(of: state.arrangement) { if holding { screen.state.hold(state.visible(all, now: repository.now)) } }
        .searchable(text: $screen.state.search, placement: .toolbar, prompt: Text("Search apps, places and countries"))
        .searchFocused($searching).findShortcut($searching)
        .toolbar { toolbar }
        .inspector(isPresented: $screen.showsInspector) { inspector.inspectorColumnWidth(min: 260, ideal: 300, max: 460) }
        .confirmationDialog("Clear the list of places?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) {
                take(screen.clear())
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                """
                This empties the list and its file. New connections are recorded from now on, and recent ones that the Map still remembers can \
                come back. Your rules stay.
                """
            )
        }
        .errorAlert($screen.state.error)
        .task(id: screen.statusToken) { await screen.keepStatusesFresh { if screen.state.isNews($0) { screen.state.receive(statuses: $0) } } }
    }

    // MARK: filters

    private func controlBar(all: [DestinationRow], shown: Int) -> some View {
        let programs = DestinationsScreenModel.programs(in: all)
        let countries = DestinationsScreenModel.countries(in: all)
        @Bindable var screen = screen
        return HStack(spacing: 10) {
            Picker("Show", selection: $screen.state.statusFilter) { ForEach(DestinationStatusFilter.allCases) { Text(verbatim: $0.title).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            Menu {
                Button("All Apps") { screen.state.programFilter = nil }
                Divider()
                ForEach(programs, id: \.key) { path, name in Button(name) { screen.state.programFilter = path } }
            } label: {
                Label(state.programFilter.map(AppName.of) ?? tr("All Apps"), systemImage: "app")
            }
            .fixedSize().help("Show only one app")
            Menu {
                Button("All Countries") { screen.state.countryFilter = nil }
                Divider()
                ForEach(countries, id: \.self) { code in
                    Button(DestinationsScreenModel.flag(code) + DestinationsScreenModel.countryName(code)) { screen.state.countryFilter = code }
                }
            } label: {
                Label(state.countryFilter.map(DestinationsScreenModel.countryName) ?? tr("All Countries"), systemImage: "globe")
            }
            .fixedSize().help("Show only one country")
            Picker("Last Seen", selection: $screen.state.timeFilter) {
                ForEach(DestinationTimeFilter.allCases) { Text(verbatim: $0.title).tag($0) }
            }
            .labelsHidden().fixedSize().help("Show only places reached in this time")
            Spacer(minLength: 8)
            if state.filtersActive {
                Text(verbatim: String(format: tr("%d shown"), shown)).lineLimit(1).font(.callout).foregroundStyle(.secondary)
                Button("Reset Filters") { screen.state.resetFilters() }.controlSize(.small)
            }
        }
    }

    // MARK: table

    private func table(_ rows: [DestinationRow]) -> some View {
        columnsAndRows(rows)
            .contextMenu(forSelectionType: String.self) { ids in
                actionMenu(records: records(for: ids))
            } primaryAction: { _ in
                Motion.run(.standard) { screen.showsInspector = true }
            }
            .onCopyCommand {
                let lines = DestinationsScreenModel.serverLines(selectedRecords)
                return lines.isEmpty ? [] : [NSItemProvider(object: lines.joined(separator: "\n") as NSString)]
            }
            .onHover { pointerOnList = $0 }
            .overlay { if rows.isEmpty { nothingFound } }
    }
    private func columnsAndRows(_ rows: [DestinationRow]) -> some View {
        @Bindable var screen = screen
        return Table(
            of: DestinationRow.self, selection: $screen.selection, sortOrder: $screen.state.sortOrder, columnCustomization: $columns
        ) {
            TableColumn("") { row in verdict(row.record.lastOutcome) }.width(18)
            TableColumn("App", value: \.program) { row in
                HStack(spacing: 6) {
                    AppIcon(path: row.record.processPath, size: 18)
                    Text(verbatim: row.program).lineLimit(1)
                }.help(row.record.processPath)
            }.width(min: 80, ideal: 116)
            TableColumn("Place", value: \.server) { row in Text(verbatim: row.server).lineLimit(1).truncationMode(.middle).help(row.server) }.width(
                min: 110, ideal: 160)
            TableColumn("Location", value: \.place) { row in
                Text(verbatim: row.record.country.map { DestinationsScreenModel.flag($0) }.map { $0 + row.place } ?? row.place).lineLimit(1).foregroundStyle(
                    .secondary)
            }.width(min: 80, ideal: 110)
            TableColumn("Connections", value: \.connections) { row in Text(verbatim: row.connections.formatted()).monospacedDigit() }.width(min: 56, ideal: 70)
            TableColumn("Blocked", value: \.denied) { row in
                Text(verbatim: row.denied.formatted()).monospacedDigit().foregroundStyle(row.denied > 0 ? Theme.deny : .secondary)
            }.width(min: 44, ideal: 56).customizationID("blocked").defaultVisibility(.hidden)
            TableColumn("Data", value: \.data) { row in
                Text(verbatim: "↑ " + bytes(row.record.bytesSent) + "  ↓ " + bytes(row.record.bytesReceived)).font(.callout.monospacedDigit()).lineLimit(1)
                    .foregroundStyle(.secondary)
            }.width(min: 104, ideal: 120)
            TableColumn("First seen", value: \.firstSeen) { row in
                Text(verbatim: Self.short(row.firstSeen)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }.width(min: 84, ideal: 96).customizationID("firstSeen").defaultVisibility(.hidden)
            TableColumn("Last seen", value: \.lastSeen) { row in
                Text(verbatim: Self.short(row.lastSeen)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }.width(min: 80, ideal: 92)
            TableColumn("Your Rules", value: \.statusRank) { row in statusLabel(row.status).help(row.status?.detail ?? "") }.width(min: 80, ideal: 92)
        } rows: {
            draggable(rows)
        }
    }
    /// A place can be dragged onto a page that blocks or allows sites.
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
    private func records(for ids: Set<String>) -> [DestinationRecord] { log.records.filter { ids.contains($0.key) } }
    private func bytes(_ n: UInt64) -> String { Theme.bytes(n) }
    private static func short(_ date: Date) -> String { date.formatted(.dateTime.day().month(.abbreviated).hour().minute()) }

    @ViewBuilder private func verdict(_ outcome: MonitorOutcome) -> some View {
        switch outcome {
        case .allowed: VerdictGlyph(action: .allow, size: 14).accessibilityLabel(Text("Allowed"))
        case .denied: VerdictGlyph(action: .deny, size: 14).accessibilityLabel(Text("Blocked"))
        case .unknown:
            Image(systemName: "questionmark.circle").font(.system(size: Theme.FontSize.pt14)).foregroundStyle(.secondary).accessibilityLabel(Text("Unknown"))
        }
    }
    @ViewBuilder private func statusLabel(_ status: DestinationStatus?) -> some View {
        switch status?.kind {
        case .blocked?:
            Label {
                Text(verbatim: status?.title ?? "")
            } icon: {
                Image(systemName: "nosign")
            }.foregroundStyle(Theme.deny).lineLimit(1)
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
            Label("No places recorded yet", systemImage: "list.bullet.rectangle")
        } description: {
            let recording = settingsStore.settings.monitor.recordsDestinations
            Text(
                verbatim: tr(
                    """
                    Every place your apps connect to appears here: when, how often, how much data, and whether it was allowed. Pick one to \
                    block or allow it. The list stays on this Mac.
                    """
                )
                    + (recording ? "" : "\n\n" + tr("Recording is off right now.")))
        } actions: {
            if !settingsStore.settings.monitor.recordDestinations {
                Button("Turn On Recording") { settingsStore.settings.monitor.recordDestinations = true }
            } else if log.fileExists {
                Button("Show CSV in Finder") { showInFinder() }
            }
        }
    }

    // MARK: toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button {
                showInFinder()
            } label: {
                Label("Show CSV in Finder", systemImage: "folder")
            }.help("Show the list as a file in Finder")
            Button {
                exportCopy()
            } label: {
                Label("Export Copy…", systemImage: "square.and.arrow.up")
            }.disabled(log.records.isEmpty).help("Save a copy of the rows shown as a CSV file")
            Button(role: .destructive) {
                confirmClear = true
            } label: {
                Label("Clear List…", systemImage: "trash")
            }.disabled(log.records.isEmpty).help("Forget every place")
            Button {
                Motion.run(.standard) { screen.showsInspector.toggle() }
            } label: {
                Label("Inspector", systemImage: "sidebar.right")
            }.help("Show or hide the inspector")
        }
    }
    private func showInFinder() { if let failed = screen.showInFinder() { screen.state.receive(failed) } }
    private func exportCopy() {
        let rows = listedRows.map(\.record)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "destinations.csv"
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
    private func blockEverywhere(_ records: [DestinationRecord]) { take(screen.blockEverywhere(records)) }
    private func blockForProgram(_ records: [DestinationRecord]) { take(screen.blockForProgram(records)) }
    private func allow(_ records: [DestinationRecord], profile: Profile?) { take(screen.allow(records, profile: profile)) }
    private func showInMonitor(_ r: DestinationRecord) { screen.showInMonitor(r) }
    private func copy(_ lines: [String]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    /// The same actions in the context menu and under the inspector.
    @ViewBuilder private func actionMenu(records: [DestinationRecord]) -> some View {
        if !records.isEmpty {
            let editable = !settingsStore.editingLocked
            Button("Block Everywhere") { blockEverywhere(records) }.disabled(!editable)
            Button("Block for This App") { blockForProgram(records) }.disabled(!editable)
            Menu("Allow in Profile") {
                Button("All Profiles") { allow(records, profile: nil) }
                if !repository.profiles.isEmpty { Divider() }
                ForEach(repository.shownProfiles, id: \.id) { p in Button(p.name) { allow(records, profile: p) } }
            }.disabled(!editable)
            Divider()
            if records.count == 1 { Button("Show on the Map") { showInMonitor(records[0]) } }
            Button("Copy Place") { copy(DestinationsScreenModel.serverLines(records)) }
            Button("Copy App and Place") { copy(DestinationsScreenModel.programAndServerLines(records)) }
            Button("Copy Address") { copy(DestinationsScreenModel.addressLines(records)) }.disabled(records.allSatisfy(\.addresses.isEmpty))
        }
    }

    // MARK: inspector

    @ViewBuilder private var inspector: some View {
        let chosen = selectedRecords
        if chosen.isEmpty {
            InfoPanel(
                title: "History", symbol: "list.bullet.rectangle",
                text:
                    """
                    Pick a row to see its details and decide about it. Block Everywhere blocks the place for every app, through My Blocklist. \
                    Allow in Profile lets one app reach it, even if a blocklist names it.
                    """
            )
        } else if chosen.count > 1 {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: String(format: tr("%d places selected"), chosen.count)).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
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
            HStack {
                Button {
                    blockEverywhere(records)
                } label: {
                    Label("Block Everywhere", systemImage: "nosign")
                }.disabled(!editable)
                Button {
                    blockForProgram(records)
                } label: {
                    Label("Block for This App", systemImage: "app.badge.checkmark")
                }.disabled(!editable)
            }
            .labelStyle(.titleAndIcon).controlSize(.small)
            HStack {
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
            HStack {
                Button {
                    copy(DestinationsScreenModel.serverLines(records))
                } label: {
                    Label("Copy Place", systemImage: "doc.on.doc")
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
}
