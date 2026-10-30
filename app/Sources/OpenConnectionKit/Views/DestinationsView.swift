import SwiftUI
import UniformTypeIdentifiers
import PolicyCore

/// Every place programs connected to (`AppModel.destinations`, written to destinations.csv): review it, then block a server for every
/// program, block it for one program, or allow it in a profile. Whether a row is blocked is worked out from today's rules.
struct DestinationsView: View {
    @Bindable var model: AppModel
    init(model: AppModel) { self.model = model }

    enum StatusFilter: String, CaseIterable, Identifiable {
        case all, blocked, allowed, undecided
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: tr("All")
            case .blocked: tr("Blocked")
            case .allowed: tr("Allowed")
            case .undecided: tr("Never decided")
            }
        }
    }
    /// One table row: a record with what the rules say about it now, and the sortable values.
    struct Row: Identifiable {
        let record: DestinationRecord
        let status: DestinationStatus?
        var id: String { record.key }
        var program: String { record.processName }
        var server: String { record.destination }
        var place: String { DestinationsView.place(record) }
        var connections: Int { record.connections }
        var denied: Int { record.denied }
        var data: UInt64 { record.bytesSent + record.bytesReceived }
        var firstSeen: Date { record.firstSeen }
        var lastSeen: Date { record.lastSeen }
        var statusRank: Int {
            switch status?.kind {
            case .blocked?: 0
            case .allowed?: 1
            default: 2
            }
        }
    }

    @State private var search = ""
    @State private var statusFilter = StatusFilter.all
    @State private var programFilter: String?
    @State private var countryFilter: String?
    @State private var sortOrder = [KeyPathComparator(\Row.lastSeen, order: .reverse)]
    @State private var selection = Set<String>()
    @State private var showInspector = false
    @State private var statuses: [String: DestinationStatus] = [:]
    @State private var statusesReady = false
    @State private var confirmClear = false
    @State private var notice: String?
    @State private var error: String?

    private var store: RuleStore { model.store }
    private var log: DestinationLog { model.destinations }

    // MARK: data

    private var allRows: [Row] { log.records.map { Row(record: $0, status: statusesReady ? statuses[$0.key] ?? .unknown : nil) } }
    private func visible(_ rows: [Row]) -> [Row] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return rows.filter { row in
            switch statusFilter {
            case .all: break
            case .blocked: if row.status?.kind != .blocked { return false }
            case .allowed: if row.status?.kind != .allowed { return false }
            case .undecided: if let k = row.status?.kind, k != .unknown { return false }
            }
            if let programFilter, row.record.processPath != programFilter { return false }
            if let countryFilter, row.record.country != countryFilter { return false }
            if q.isEmpty { return true }
            let r = row.record
            return ([r.processPath, r.destination, r.country ?? "", r.city ?? "", row.place] + r.addresses).contains { $0.lowercased().contains(q) }
        }.sorted(using: sortOrder)
    }
    private var selectedRecords: [DestinationRecord] { log.records.filter { selection.contains($0.key) } }
    private var filtersActive: Bool {
        statusFilter != .all || programFilter != nil || countryFilter != nil || !search.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Re-read about every ten seconds, and at once when the rows, the rules or the profile change.
    private var token: String {
        let groups = store.groups.map { "\($0.id)\($0.enabled)\($0.disabledInProfiles ?? [])" }.joined()
        return "\(log.records.count)|\(store.rules.count)|\(store.ruleMetadata.count)|\(store.activeProfileID ?? "")|\(groups)"
    }
    private func refreshStatuses() async {
        let records = log.records
        let config = store.configuration
        let profile = store.activeProfileID
        let names = store.groupMetadata.mapValues(\.name)
        let now = store.now
        let result = await Task.detached(priority: .utility) {
            DestinationStatus.evaluate(records, configuration: config, profileID: profile, groupNames: names, at: now)
        }.value
        statuses = result
        statusesReady = true
    }

    // MARK: header text

    private func subtitle(servers: Int, programs: Int) -> String {
        let counts: String
        switch (servers, programs) {
        case (1, 1): counts = tr("1 server from 1 program")
        case (1, _): counts = String(format: tr("1 server from %d programs"), programs)
        case (_, 1): counts = String(format: tr("%d servers from 1 program"), servers)
        default: counts = String(format: tr("%d servers from %d programs"), servers, programs)
        }
        let file =
            model.store.settings.monitor.recordsDestinations
            ? String(format: tr("recorded to %@"), log.fileURL?.lastPathComponent ?? "destinations.csv") : tr("recording is off")
        return counts + " · " + file
    }
    static func place(_ r: DestinationRecord) -> String {
        guard let country = r.country, !country.isEmpty else { return "–" }
        if country == "local" { return tr("Local network") }
        let name = Locale.current.localizedString(forRegionCode: country) ?? country
        return [r.city, name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
    static func short(_ date: Date) -> String { date.formatted(.dateTime.day().month(.abbreviated).hour().minute()) }
    private static func flag(_ code: String) -> String {
        guard code.count == 2, code.unicodeScalars.allSatisfy({ $0.isASCII }) else { return "" }
        return String(code.uppercased().unicodeScalars.compactMap { Unicode.Scalar(127_397 + $0.value) }.map(Character.init)) + " "
    }

    // MARK: body

    var body: some View {
        let all = allRows
        let rows = visible(all)
        VStack(spacing: 8) {
            controlBar(all: all, shown: rows.count)
            if let notice { noticeStrip(notice) }
            if let problem = log.lastError { Banner(text: problem) }
            if all.isEmpty { emptyState } else { table(rows) }
        }
        .padding([.horizontal, .top], 12)
        .navigationTitle(tr("Destinations"))
        // The count line once, in the title bar, instead of a second title card under it.
        .navigationSubtitle(subtitle(servers: all.count, programs: Set(all.map(\.record.processPath)).count))
        .onAppear { model.monitor.watch() }.onDisappear { model.monitor.unwatch() }
        .searchable(text: $search, placement: .toolbar, prompt: Text("Search programs, servers and places"))
        .toolbar { toolbar }
        .inspector(isPresented: $showInspector) { inspector.inspectorColumnWidth(min: 260, ideal: 300, max: 460) }
        .confirmationDialog("Clear the destination list?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) {
                log.clearAndSave()
                selection = []
                notice = tr("The destination list was cleared.")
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
        .errorAlert($error)
        .task(id: token) {
            while !Task.isCancelled {
                await refreshStatuses()
                try? await model.clock.sleep(for: 10)
            }
        }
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
                notice = nil
            } label: {
                Image(systemName: "xmark")
            }.buttonStyle(.borderless).accessibilityLabel(Text("Dismiss"))
        }
        .padding(8).background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: filters

    private func controlBar(all: [Row], shown: Int) -> some View {
        let programs = Dictionary(all.map { ($0.record.processPath, $0.record.processName) }, uniquingKeysWith: { a, _ in a }).sorted {
            $0.value.localizedCaseInsensitiveCompare($1.value) == .orderedAscending
        }
        let countries = Set(all.compactMap(\.record.country)).sorted { Self.countryName($0) < Self.countryName($1) }
        return HStack(spacing: 10) {
            Picker("Show", selection: $statusFilter) { ForEach(StatusFilter.allCases) { Text(verbatim: $0.title).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            Menu {
                Button("All Programs") { programFilter = nil }
                Divider()
                ForEach(programs, id: \.key) { path, name in Button(name) { programFilter = path } }
            } label: {
                Label(programFilter.map { ($0 as NSString).lastPathComponent } ?? tr("All Programs"), systemImage: "app")
            }
            .fixedSize().help("Show only one program")
            Menu {
                Button("All Countries") { countryFilter = nil }
                Divider()
                ForEach(countries, id: \.self) { code in Button(Self.flag(code) + Self.countryName(code)) { countryFilter = code } }
            } label: {
                Label(countryFilter.map(Self.countryName) ?? tr("All Countries"), systemImage: "globe")
            }
            .fixedSize().help("Show only one country")
            Spacer(minLength: 8)
            if filtersActive {
                Text(verbatim: String(format: tr("%d shown"), shown)).font(.callout).foregroundStyle(.secondary)
                Button("Reset Filters") {
                    statusFilter = .all
                    programFilter = nil
                    countryFilter = nil
                    search = ""
                }.controlSize(.small)
            }
        }
    }
    private static func countryName(_ code: String) -> String {
        code == "local" ? tr("Local network") : (Locale.current.localizedString(forRegionCode: code) ?? code)
    }

    // MARK: table

    private func table(_ rows: [Row]) -> some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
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
                Text(verbatim: row.record.country.map { Self.flag($0) }.map { $0 + row.place } ?? row.place).lineLimit(1).foregroundStyle(.secondary)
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
        .overlay { if rows.isEmpty { ContentUnavailableView.search(text: search) } }
    }
    private func records(for ids: Set<String>) -> [DestinationRecord] { log.records.filter { ids.contains($0.key) } }
    private func bytes(_ n: UInt64) -> String { Theme.bytes(n) }

    @ViewBuilder private func verdict(_ outcome: MonitorOutcome) -> some View {
        switch outcome {
        case .allowed: VerdictGlyph(action: .allow, size: 14)
        case .denied: VerdictGlyph(action: .deny, size: 14)
        case .unknown: Image(systemName: "questionmark.circle").font(.system(size: 14)).foregroundStyle(.secondary).accessibilityLabel(Text("Unknown"))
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
            let recording = store.settings.monitor.recordsDestinations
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
            if !store.settings.monitor.recordDestinations {
                Button("Turn On Recording") { store.settings.monitor.recordDestinations = true }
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
    private func showInFinder() {
        if !log.showInFinder() { error = tr("There is no destinations file yet. It is written once a connection has been recorded.") }
    }
    private func exportCopy() {
        let rows = visible(allRows).map(\.record)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "destinations.csv"
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try log.export(rows, to: url)
                notice = String(format: tr("Saved %d rows to %@."), rows.count, url.lastPathComponent)
            } catch { self.error = String(describing: error) }
        }
    }

    // MARK: actions

    private func run(_ success: String, _ work: () throws -> Void) {
        do {
            try work()
            notice = success
            model.simulation.refresh()
            Task { await refreshStatuses() }
        } catch { self.error = String(describing: error) }
    }
    private func blockEverywhere(_ records: [DestinationRecord]) {
        let servers = Array(Set(records.map { $0.destination.lowercased() })).sorted()
        run(
            servers.count == 1
                ? String(format: tr("Blocked %@ for every program (in My Blocklist)."), servers[0])
                : String(format: tr("Blocked %d servers for every program (in My Blocklist)."), servers.count)
        ) {
            for s in servers { try store.blockEverywhere(destination: s) }
        }
    }
    private func blockForProgram(_ records: [DestinationRecord]) {
        run(
            records.count == 1
                ? String(format: tr("Blocked %@ for %@."), records[0].destination, records[0].processName)
                : String(format: tr("Blocked %d program and server pairs."), records.count)
        ) {
            for r in records { try store.blockForProgram(r) }
        }
    }
    private func allow(_ records: [DestinationRecord], profile: Profile?) {
        let where_ = profile.map { String(format: tr("in the profile %@"), $0.name) } ?? tr("in every profile")
        run(
            records.count == 1
                ? String(format: tr("Allowed %@ to reach %@ %@."), records[0].processName, records[0].destination, where_)
                : String(format: tr("Allowed %d program and server pairs %@."), records.count, where_)
        ) {
            for r in records { try store.allow(r, inProfile: profile?.id) }
        }
    }
    private func showInMonitor(_ r: DestinationRecord) {
        model.monitor.search = r.destination
        model.windowOpener?("monitor")
    }
    private func copy(_ lines: [String]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    /// The same actions in the context menu and under the inspector.
    @ViewBuilder private func actionMenu(records: [DestinationRecord]) -> some View {
        if !records.isEmpty {
            let editable = !store.editingLocked
            Button("Block Everywhere") { blockEverywhere(records) }.disabled(!editable)
            Button("Block for This Program") { blockForProgram(records) }.disabled(!editable)
            Menu("Allow in Profile") {
                Button("All Profiles") { allow(records, profile: nil) }
                if !store.profiles.isEmpty { Divider() }
                ForEach(store.profiles, id: \.id) { p in Button(p.name) { allow(records, profile: p) } }
            }.disabled(!editable)
            Divider()
            if records.count == 1 { Button("Show in Network Monitor") { showInMonitor(records[0]) } }
            Button("Copy Server") { copy(Array(Set(records.map(\.destination))).sorted()) }
            Button("Copy Program and Server") { copy(records.map { "\($0.processName) → \($0.destination)" }) }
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
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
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
                    if statusesReady {
                        statusLabel(statuses[r.key] ?? .unknown).font(.callout.weight(.medium))
                        if let d = statuses[r.key], d.kind != .unknown {
                            Text(verbatim: d.detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    actionButtons([r])
                    Divider()
                    RuleFactsGrid(facts: facts(r))
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
    private func facts(_ r: DestinationRecord) -> [(String, String)] {
        var f: [(String, String)] = [(tr("Program"), r.processPath), (tr("Server"), r.destination)]
        if !r.addresses.isEmpty { f.append((tr("Addresses"), r.addresses.joined(separator: ", "))) }
        if !r.ports.isEmpty { f.append((tr("Ports"), r.ports.map(String.init).joined(separator: ", "))) }
        f.append((tr("Place"), Self.place(r)))
        f.append((tr("Connections"), r.connections.formatted() + (r.denied > 0 ? " (" + String(format: tr("%d denied"), r.denied) + ")" : "")))
        f.append((tr("Sent"), bytes(r.bytesSent)))
        f.append((tr("Received"), bytes(r.bytesReceived)))
        f.append((tr("First seen"), r.firstSeen.formatted(date: .abbreviated, time: .standard)))
        f.append((tr("Last seen"), r.lastSeen.formatted(date: .abbreviated, time: .standard)))
        f.append(
            (
                tr("Last verdict"),
                {
                    switch r.lastOutcome {
                    case .allowed: tr("Allowed")
                    case .denied: tr("Denied")
                    case .unknown: tr("Unknown")
                    }
                }()
            ))
        if let id = r.lastRuleID, let rule = store.rule(id) { f.append((tr("Last rule"), RuleSummary.describe(rule))) }
        return f
    }
    private func actionButtons(_ records: [DestinationRecord]) -> some View {
        let editable = !store.editingLocked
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
                    if !store.profiles.isEmpty { Divider() }
                    ForEach(store.profiles, id: \.id) { p in Button(p.name) { allow(records, profile: p) } }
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
                    copy(Array(Set(records.map(\.destination))).sorted())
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
