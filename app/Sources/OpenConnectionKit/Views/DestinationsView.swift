import SwiftUI
import UniformTypeIdentifiers
import PolicyCore

/// Every place programs connected to (`DestinationLog`, written to destinations.csv): review it, then block a server for every
/// program, block it for one program, or allow it in a profile. Whether a row is blocked is worked out from today's rules
/// (`DestinationsScreenModel`). The view keeps what is typed and picked, and renders rows.
struct DestinationsView: View {
    @Environment(DestinationsScreenModel.self) private var screen
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @State private var state = DestinationsScreenState()
    @State private var selection = Set<String>()
    @State private var showInspector = false
    @State private var confirmClear = false

    private var log: DestinationLog { screen.log }
    private var selectedRecords: [DestinationRecord] { records(for: selection) }

    // MARK: body

    var body: some View {
        let all = state.rows(of: log.records)
        let rows = state.visible(all)
        VStack(spacing: 8) {
            controlBar(all: all, shown: rows.count)
            if let notice = state.notice { noticeStrip(notice) }
            if let problem = log.lastError { Banner(text: problem) }
            if all.isEmpty { emptyState } else { table(rows) }
        }
        .padding([.horizontal, .top], Theme.Spacing.pt12)
        .navigationTitle(tr("Destinations"))
        // The count line once, in the title bar, instead of a second title card under it.
        .navigationSubtitle(screen.subtitle(servers: all.count, programs: Set(all.map(\.record.processPath)).count))
        .onAppear { screen.screenAppeared() }.onDisappear { screen.screenDisappeared() }
        .searchable(text: $state.search, placement: .toolbar, prompt: Text("Search programs, servers and places"))
        .toolbar { toolbar }
        .inspector(isPresented: $showInspector) { inspector.inspectorColumnWidth(min: 260, ideal: 300, max: 460) }
        .confirmationDialog("Clear the destination list?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) {
                state.receive(screen.clear())
                selection = []
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                """
                This forgets every recorded row and empties destinations.csv. Programs are recorded again from now on, and connections still in the \
                monitor's history can reappear. Your rules are not touched.
                """
            )
        }
        .errorAlert($state.error)
        .task(id: screen.statusToken) { await screen.keepStatusesFresh { state.receive(statuses: $0) } }
    }

    private func noticeStrip(_ text: String) -> some View {
        HStack {
            Label {
                Text(verbatim: text)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }.font(.callout)
            Spacer()
            Button {
                state.notice = nil
            } label: {
                Image(systemName: "xmark")
            }.buttonStyle(.borderless).accessibilityLabel(Text("Dismiss"))
        }
        .padding(Theme.Spacing.pt8).background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.pt6))
    }

    // MARK: filters

    private func controlBar(all: [DestinationRow], shown: Int) -> some View {
        let programs = DestinationsScreenModel.programs(in: all)
        let countries = DestinationsScreenModel.countries(in: all)
        return HStack(spacing: 10) {
            Picker("Show", selection: $state.statusFilter) { ForEach(DestinationStatusFilter.allCases) { Text(verbatim: $0.title).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            Menu {
                Button("All Programs") { state.programFilter = nil }
                Divider()
                ForEach(programs, id: \.key) { path, name in Button(name) { state.programFilter = path } }
            } label: {
                Label(state.programFilter.map { ($0 as NSString).lastPathComponent } ?? tr("All Programs"), systemImage: "app")
            }
            .fixedSize().help("Show only one program")
            Menu {
                Button("All Countries") { state.countryFilter = nil }
                Divider()
                ForEach(countries, id: \.self) { code in
                    Button(DestinationsScreenModel.flag(code) + DestinationsScreenModel.countryName(code)) { state.countryFilter = code }
                }
            } label: {
                Label(state.countryFilter.map(DestinationsScreenModel.countryName) ?? tr("All Countries"), systemImage: "globe")
            }
            .fixedSize().help("Show only one country")
            Spacer(minLength: 8)
            if state.filtersActive {
                Text(verbatim: String(format: tr("%d shown"), shown)).font(.callout).foregroundStyle(.secondary)
                Button("Reset Filters") { state.resetFilters() }.controlSize(.small)
            }
        }
    }

    // MARK: table

    private func table(_ rows: [DestinationRow]) -> some View {
        Table(rows, selection: $selection, sortOrder: $state.sortOrder) {
            TableColumn("") { row in verdict(row.record.lastOutcome) }.width(26)
            TableColumn("Program", value: \.program) { row in
                HStack(spacing: 6) {
                    DestinationIcon(path: row.record.processPath, size: 18)
                    Text(verbatim: row.program).lineLimit(1)
                }.help(row.record.processPath)
            }.width(min: 90, ideal: 105)
            TableColumn("Server", value: \.server) { row in Text(verbatim: row.server).lineLimit(1).truncationMode(.middle).help(row.server) }.width(
                min: 110, ideal: 150)
            TableColumn("Place", value: \.place) { row in
                Text(verbatim: row.record.country.map { DestinationsScreenModel.flag($0) }.map { $0 + row.place } ?? row.place).lineLimit(1).foregroundStyle(
                    .secondary)
            }.width(min: 70, ideal: 90)
            TableColumn("Connections", value: \.connections) { row in Text(verbatim: row.connections.formatted()).monospacedDigit() }.width(min: 62, ideal: 70)
            TableColumn("Denied", value: \.denied) { row in
                Text(verbatim: row.denied.formatted()).monospacedDigit().foregroundStyle(row.denied > 0 ? Theme.deny : .secondary)
            }.width(min: 44, ideal: 50)
            TableColumn("Data", value: \.data) { row in
                Text(verbatim: "↑ " + bytes(row.record.bytesSent) + "  ↓ " + bytes(row.record.bytesReceived)).font(.callout.monospacedDigit()).lineLimit(1)
                    .foregroundStyle(.secondary)
            }.width(min: 112, ideal: 130)
            TableColumn("First seen", value: \.firstSeen) { row in
                Text(verbatim: Self.short(row.firstSeen)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }.width(min: 84, ideal: 96)
            TableColumn("Last seen", value: \.lastSeen) { row in
                Text(verbatim: Self.short(row.lastSeen)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }.width(min: 84, ideal: 96)
            TableColumn("Rules", value: \.statusRank) { row in statusLabel(row.status).help(row.status?.detail ?? "") }.width(min: 84, ideal: 108)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            actionMenu(records: records(for: ids))
        } primaryAction: { _ in
            showInspector = true
        }
        .overlay { if rows.isEmpty { ContentUnavailableView.search(text: state.search) } }
    }
    private func records(for ids: Set<String>) -> [DestinationRecord] { log.records.filter { ids.contains($0.key) } }
    private func bytes(_ n: UInt64) -> String { Theme.bytes(n) }
    private static func short(_ date: Date) -> String { date.formatted(.dateTime.day().month(.abbreviated).hour().minute()) }

    @ViewBuilder private func verdict(_ outcome: MonitorOutcome) -> some View {
        switch outcome {
        case .allowed: VerdictGlyph(action: .allow, size: 14)
        case .denied: VerdictGlyph(action: .deny, size: 14)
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
        case .unknown?: Text(verbatim: tr("Never decided")).foregroundStyle(.secondary).lineLimit(1)
        case nil: Text(verbatim: "…").foregroundStyle(.tertiary)
        }
    }

    // MARK: empty state

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No destinations recorded yet", systemImage: "list.bullet.rectangle")
        } description: {
            let recording = settingsStore.settings.monitor.recordsDestinations
            Text(
                verbatim: tr(
                    """
                    Every program and server it connects to is recorded here and in the file destinations.csv in your Library folder: when it was first \
                    and last seen, how many connections, how much data and the verdict. Nothing is sent anywhere. Review the list, then block a server \
                    for every program, block it for one program, or allow it in a profile.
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
            }.help("Show destinations.csv in Finder")
            Button {
                exportCopy()
            } label: {
                Label("Export Copy…", systemImage: "square.and.arrow.up")
            }.disabled(log.records.isEmpty).help("Save a copy of the rows shown as a CSV file")
            Button(role: .destructive) {
                confirmClear = true
            } label: {
                Label("Clear…", systemImage: "trash")
            }.disabled(log.records.isEmpty).help("Forget every recorded destination")
            Button {
                showInspector.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.right")
            }.help("Show or hide the inspector")
        }
    }
    private func showInFinder() { if let failed = screen.showInFinder() { state.receive(failed) } }
    private func exportCopy() {
        let rows = state.visible(state.rows(of: log.records)).map(\.record)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "destinations.csv"
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            state.receive(screen.export(rows, to: url))
        }
    }

    // MARK: actions

    /// Shows how an action ended and, when it changed the rules, re-reads the statuses at once.
    private func take(_ outcome: DestinationActionOutcome) {
        state.receive(outcome)
        if outcome.succeeded { Task { state.receive(statuses: await screen.evaluateStatuses()) } }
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
            Button("Block for This Program") { blockForProgram(records) }.disabled(!editable)
            Menu("Allow in Profile") {
                Button("All Profiles") { allow(records, profile: nil) }
                if !repository.profiles.isEmpty { Divider() }
                ForEach(repository.profiles, id: \.id) { p in Button(p.name) { allow(records, profile: p) } }
            }.disabled(!editable)
            Divider()
            if records.count == 1 { Button("Show in Network Monitor") { showInMonitor(records[0]) } }
            Button("Copy Server") { copy(DestinationsScreenModel.serverLines(records)) }
            Button("Copy Program and Server") { copy(DestinationsScreenModel.programAndServerLines(records)) }
        }
    }

    // MARK: inspector

    @ViewBuilder private var inspector: some View {
        let chosen = selectedRecords
        if chosen.isEmpty {
            InfoPanel(
                title: "Destinations", symbol: "list.bullet.rectangle",
                text:
                    "Select a row to see its details and decide about it. Block Everywhere adds the server's domain to My Blocklist, which applies "
                    + "to every program in every profile. Allow in Profile overrides blocklists for one program."
            )
        } else if chosen.count > 1 {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: String(format: tr("%d destinations selected"), chosen.count)).font(.title3.weight(.semibold))
                    actionButtons(chosen)
                }.padding(Theme.Spacing.pt16).frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if let r = chosen.first {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        DestinationIcon(path: r.processPath, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: r.processName).font(.title3.weight(.semibold)).lineLimit(1)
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
            }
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
                    Label("Block for This Program", systemImage: "app.badge.checkmark")
                }.disabled(!editable)
            }
            .labelStyle(.titleAndIcon).controlSize(.small)
            HStack {
                Menu {
                    Button("All Profiles") { allow(records, profile: nil) }
                    if !repository.profiles.isEmpty { Divider() }
                    ForEach(repository.profiles, id: \.id) { p in Button(p.name) { allow(records, profile: p) } }
                } label: {
                    Label("Allow in Profile", systemImage: "checkmark.circle")
                }.fixedSize().disabled(!editable)
                if records.count == 1 {
                    Button {
                        showInMonitor(records[0])
                    } label: {
                        Label("Show in Network Monitor", systemImage: "chart.xyaxis.line")
                    }
                }
            }.controlSize(.small)
            HStack {
                Button {
                    copy(DestinationsScreenModel.serverLines(records))
                } label: {
                    Label("Copy Server", systemImage: "doc.on.doc")
                }
            }.controlSize(.small)
            if !editable { Note("Rule editing is turned off in Security settings.") }
        }
    }
}

/// Icon of the application that contains the executable; a generic symbol when the file is not on this Mac.
@MainActor private enum DestinationIconCache {
    private static var cache: [String: NSImage?] = [:]
    static func icon(forExecutable path: String) -> NSImage? {
        if let hit = cache[path] { return hit }
        var target = path
        if let r = path.range(of: ".app/") { target = String(path[..<r.upperBound].dropLast()) }
        let image = FileManager.default.fileExists(atPath: target) ? NSWorkspace.shared.icon(forFile: target) : nil
        cache[path] = .some(image)
        return image
    }
}
private struct DestinationIcon: View {
    let path: String
    let size: CGFloat
    var body: some View {
        if let image = DestinationIconCache.icon(forExecutable: path) {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: size, height: size).accessibilityHidden(true)
        } else {
            Image(systemName: "terminal").font(.system(size: size * 0.6)).foregroundStyle(.secondary).frame(width: size, height: size).accessibilityHidden(true)
        }
    }
}
