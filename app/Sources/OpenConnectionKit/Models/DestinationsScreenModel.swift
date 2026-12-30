import Clocks
import Foundation
import Observation
import PolicyCore

/// One table row of the Destinations list: a record with what the rules say about it now, and the sortable values.
public struct DestinationRow: Identifiable, Sendable {
    public let record: DestinationRecord
    public let status: DestinationStatus?
    public var id: String { record.key }
    public var program: String { AppName.of(record.processPath) }
    public var server: String { record.destination }
    public var place: String { DestinationsScreenModel.place(record) }
    public var connections: Int { record.connections }
    public var denied: Int { record.denied }
    public var data: UInt64 { record.bytesSent + record.bytesReceived }
    public var firstSeen: Date { record.firstSeen }
    public var lastSeen: Date { record.lastSeen }
    public var statusRank: Int {
        switch status?.kind {
        case .blocked?: 0
        case .allowed?: 1
        default: 2
        }
    }
}

/// Which rows the Destinations list shows by what the rules say about them.
public enum DestinationStatusFilter: String, CaseIterable, Identifiable, Sendable {
    case all, blocked, allowed, undecided
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .all: tr("All")
        case .blocked: tr("Blocked")
        case .allowed: tr("Allowed")
        case .undecided: tr("No rule")
        }
    }
}

/// Which places the list shows by when they were last reached.
public enum DestinationTimeFilter: String, CaseIterable, Identifiable, Sendable {
    case all, today, week, month
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .all: tr("Any Time")
        case .today: tr("Today")
        case .week: tr("Last 7 Days")
        case .month: tr("Last 30 Days")
        }
    }
    /// The earliest "last seen" that still counts; nil when every place does.
    func start(before now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .all: nil
        case .today: calendar.startOfDay(for: now)
        case .week: now.addingTimeInterval(-7 * 86_400)
        case .month: now.addingTimeInterval(-30 * 86_400)
        }
    }
}

/// What the History screen has typed, picked and last heard. The screen model keeps it, so it is still there after another page.
public struct DestinationsScreenState {
    public var search = "" { didSet { heldOrder = nil } }
    public var statusFilter = DestinationStatusFilter.all { didSet { heldOrder = nil } }
    public var programFilter: String? { didSet { heldOrder = nil } }
    public var countryFilter: String? { didSet { heldOrder = nil } }
    public var timeFilter = DestinationTimeFilter.all { didSet { heldOrder = nil } }
    public var sortOrder = [KeyPathComparator(\DestinationRow.lastSeen, order: .reverse)] { didSet { heldOrder = nil } }
    public private(set) var statuses: [String: DestinationStatus] = [:]
    public private(set) var statusesReady = false
    public var error: String?
    /// The rows' order while the person is on the list, so that nothing moves under the pointer.
    public private(set) var heldOrder: [String]?

    public init() {}

    /// Keeps these rows where they are, or lets the list sort itself again.
    public mutating func hold(_ rows: [DestinationRow]?) { heldOrder = rows?.map(\.id) }
    /// Changes with every sort, search and filter the person chooses: the order is then theirs to see at once.
    public var arrangement: [String] {
        [search, statusFilter.rawValue, programFilter ?? "", countryFilter ?? "", timeFilter.rawValue, String(describing: sortOrder)]
    }

    public mutating func receive(statuses: [String: DestinationStatus]) {
        self.statuses = statuses
        statusesReady = true
    }
    /// Lets go of the statuses. The list says nothing about its places until they are worked out again.
    mutating func forgetStatuses() {
        statuses = [:]
        statusesReady = false
        heldOrder = nil
    }
    /// Whether these statuses are other ones than the page shows. The page and all its rows are laid out again with each it receives.
    func isNews(_ new: [String: DestinationStatus]) -> Bool { !statusesReady || new != statuses }
    /// What went well is said by the strip at the bottom of the window; only a failure is kept here.
    public mutating func receive(_ outcome: DestinationActionOutcome) {
        if case .failed(let text) = outcome { error = text }
    }
    /// The status of a record: nil until the first evaluation, then what it found or unknown.
    public func status(of record: DestinationRecord) -> DestinationStatus? { statusesReady ? statuses[record.key] ?? .unknown : nil }
    public func rows(of records: [DestinationRecord]) -> [DestinationRow] { records.map { DestinationRow(record: $0, status: status(of: $0)) } }

    /// The filter and search rule, then the sort. While the order is held, rows stay where they are and new ones come at the end.
    public func visible(_ rows: [DestinationRow], now: Date = .distantPast) -> [DestinationRow] {
        let since = timeFilter.start(before: now)
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let sorted = rows.filter { row in
            if let since, row.lastSeen < since { return false }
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
        guard let heldOrder else { return sorted }
        let places = Dictionary(heldOrder.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
        return sorted.enumerated().sorted { (places[$0.element.id] ?? heldOrder.count, $0.offset) < (places[$1.element.id] ?? heldOrder.count, $1.offset) }
            .map(\.element)
    }
    public var filtersActive: Bool {
        statusFilter != .all || programFilter != nil || countryFilter != nil || timeFilter != .all
            || !search.trimmingCharacters(in: .whitespaces).isEmpty
    }
    public mutating func resetFilters() {
        statusFilter = .all
        programFilter = nil
        countryFilter = nil
        timeFilter = .all
        search = ""
    }
}

/// How one action on destinations ended, already in words: the view shows a notice or an error for it.
public enum DestinationActionOutcome: Equatable, Sendable {
    case done(String), failed(String)
    var succeeded: Bool { if case .done = self { true } else { false } }
}

/// What the Destinations screen asks of the app: its header text, the statuses on a schedule, and the actions on records.
@MainActor @Observable public final class DestinationsScreenModel {
    /// Seconds between re-reads of the statuses while nothing changes.
    public static let statusInterval: TimeInterval = 10
    public let log: DestinationLog
    public var state = DestinationsScreenState()
    public var selection = Set<String>()
    public var showsInspector = false
    private let history: ChangeHistory
    private let repository: RuleRepository
    private let settings: SettingsStore
    private let simulation: Simulation
    private let monitor: MonitorScreenModel
    private let navigator: Navigator
    private let clock: any WallClock

    public init(
        log: DestinationLog, repository: RuleRepository, settings: SettingsStore, simulation: Simulation, monitor: MonitorScreenModel, navigator: Navigator,
        history: ChangeHistory, clock: any WallClock
    ) {
        self.history = history
        self.log = log
        self.repository = repository
        self.settings = settings
        self.simulation = simulation
        self.monitor = monitor
        self.navigator = navigator
        self.clock = clock
    }

    /// The picked places among the listed ones. What a search or a filter hides is not acted on.
    public func listedSelection(_ rows: [DestinationRow]) -> [DestinationRecord] { rows.filter { selection.contains($0.id) }.map(\.record) }

    // MARK: while the screen shows

    /// The monitor's feed keeps recording while the screen shows.
    public func screenAppeared() { monitor.feed.watch() }
    public func screenDisappeared() { monitor.feed.unwatch() }

    // MARK: statuses

    /// Changes when the rows, the rules or the profile change, which re-reads the statuses at once.
    public var statusToken: String {
        let groups = repository.groups.map { "\($0.id)\($0.enabled)\($0.disabledInProfiles ?? [])" }.joined()
        return "\(log.records.count)|\(repository.rules.count)|\(repository.ruleMetadata.count)|\(repository.activeProfileID ?? "")|\(groups)"
    }
    /// What today's rules say about every record, worked out off the main thread.
    public func evaluateStatuses() async -> [String: DestinationStatus] {
        let records = log.records
        let config = repository.configuration
        let profile = repository.activeProfileID
        let names = repository.groupMetadata.mapValues(\.name)
        let now = repository.now
        return await Task.detached(priority: .utility) {
            DestinationStatus.evaluate(records, configuration: config, profileID: profile, groupNames: names, at: now)
        }.value
    }
    /// Delivers the statuses now and about every ten seconds until cancelled.
    public func keepStatusesFresh(_ deliver: ([String: DestinationStatus]) -> Void) async {
        while !Task.isCancelled {
            deliver(await evaluateStatuses())
            try? await clock.sleep(for: Self.statusInterval)
        }
    }

    // MARK: text

    /// The count line in the title bar.
    public func subtitle(servers: Int, programs: Int) -> String {
        let counts: String
        switch (servers, programs) {
        case (1, 1): counts = tr("1 place, 1 app")
        case (1, _): counts = String(format: tr("1 place, %d apps"), programs)
        case (_, 1): counts = String(format: tr("%d places, 1 app"), servers)
        default: counts = String(format: tr("%d places, %d apps"), servers, programs)
        }
        return settings.settings.monitor.recordsDestinations ? counts : counts + " · " + tr("recording is off")
    }
    nonisolated public static func place(_ r: DestinationRecord) -> String {
        guard let country = r.country, !country.isEmpty else { return "–" }
        if country == "local" { return tr("Local network") }
        let name = Locale.current.localizedString(forRegionCode: country) ?? country
        return [r.city, name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
    nonisolated public static func countryName(_ code: String) -> String {
        code == "local" ? tr("Local network") : (Locale.current.localizedString(forRegionCode: code) ?? code)
    }
    nonisolated public static func flag(_ code: String) -> String {
        guard code.count == 2, code.unicodeScalars.allSatisfy({ $0.isASCII }) else { return "" }
        return String(code.uppercased().unicodeScalars.compactMap { Unicode.Scalar(127_397 + $0.value) }.map(Character.init)) + " "
    }
    /// The program menu's choices: path and name, by name.
    public static func programs(in rows: [DestinationRow]) -> [(key: String, value: String)] {
        Dictionary(rows.map { ($0.record.processPath, $0.program) }, uniquingKeysWith: { a, _ in a }).sorted {
            $0.value.localizedCaseInsensitiveCompare($1.value) == .orderedAscending
        }
    }
    /// The country menu's choices, by name.
    public static func countries(in rows: [DestinationRow]) -> [String] { Set(rows.compactMap(\.record.country)).sorted { countryName($0) < countryName($1) } }
    /// The inspector's label and value lines for one record.
    public func facts(_ r: DestinationRecord) -> [(String, String)] {
        var f: [(String, String)] = [(tr("App"), r.processPath), (tr("Place"), r.destination)]
        if !r.addresses.isEmpty { f.append((tr("Addresses"), r.addresses.joined(separator: ", "))) }
        if !r.ports.isEmpty { f.append((tr("Ports"), r.ports.map(String.init).joined(separator: ", "))) }
        f.append((tr("Location"), Self.place(r)))
        f.append((tr("Connections"), r.connections.formatted() + (r.denied > 0 ? " (" + String(format: tr("%d blocked"), r.denied) + ")" : "")))
        f.append((tr("Sent"), ByteFormat.file(r.bytesSent)))
        f.append((tr("Received"), ByteFormat.file(r.bytesReceived)))
        f.append((tr("First seen"), r.firstSeen.formatted(date: .abbreviated, time: .standard)))
        f.append((tr("Last seen"), r.lastSeen.formatted(date: .abbreviated, time: .standard)))
        f.append((tr("Last time"), Self.verdictText(r.lastOutcome)))
        if let id = r.lastRuleID, let rule = repository.rule(id) { f.append((tr("Last rule"), RuleSummary.describe(rule))) }
        return f
    }
    private static func verdictText(_ outcome: MonitorOutcome) -> String {
        switch outcome {
        case .allowed: tr("Allowed")
        case .denied: tr("Blocked")
        case .unknown: tr("Unknown")
        }
    }

    // MARK: actions

    /// Makes a change that can be taken back and says what was done, also when everything was that way already.
    private func run(_ name: String, _ success: String, _ work: () throws -> Void) -> DestinationActionOutcome {
        do {
            try history.perform(name, saying: success) { try work() }
            if history.said?.text != success { history.say(success) }
            simulation.refresh()
            return .done(success)
        } catch { return .failed(errorText(error)) }
    }
    public func blockEverywhere(_ records: [DestinationRecord]) -> DestinationActionOutcome {
        let servers = Array(Set(records.map { $0.destination.lowercased() })).sorted()
        // The rule covers the server's whole domain, so the message names that and not the server.
        let name = RuleRepository.everywhereDestination(servers.first ?? "").value ?? ""
        return run(
            tr("Block Everywhere"),
            servers.count == 1
                ? String(format: tr("Blocked %@ for every app. It is in My Blocklist."), name)
                : String(format: tr("Blocked %d places for every app. They are in My Blocklist."), servers.count)
        ) {
            for s in servers { try repository.blockEverywhere(destination: s) }
        }
    }
    public func blockForProgram(_ records: [DestinationRecord]) -> DestinationActionOutcome {
        run(
            tr("Block for This App"),
            records.count == 1
                ? String(format: tr("Blocked %@ for %@."), records[0].destination, AppName.of(records[0].processPath))
                : String(format: tr("Blocked %d places for their apps."), records.count)
        ) {
            for r in records { try repository.blockForProgram(r) }
        }
    }
    public func allow(_ records: [DestinationRecord], profile: Profile?) -> DestinationActionOutcome {
        let where_ = profile.map { String(format: tr("in the profile %@"), $0.name) } ?? tr("in every profile")
        return run(
            tr("Allow in Profile"),
            records.count == 1
                ? String(format: tr("Allowed %@ to reach %@ %@."), AppName.of(records[0].processPath), records[0].destination, where_)
                : String(format: tr("Allowed %d places for their apps %@."), records.count, where_)
        ) {
            for r in records { try repository.allow(r, inProfile: profile?.id) }
        }
    }
    public func clear() -> DestinationActionOutcome {
        log.clearAndSave()
        selection = []
        let done = tr("The list of places was cleared.")
        history.say(done)
        return .done(done)
    }
    public func export(_ records: [DestinationRecord], to url: URL) -> DestinationActionOutcome {
        do {
            try log.export(records, to: url)
            let done = String(format: tr("Saved %d rows to %@."), records.count, url.lastPathComponent)
            history.say(done)
            return .done(done)
        } catch { return .failed(errorText(error)) }
    }
    /// nil when Finder showed the file.
    public func showInFinder() -> DestinationActionOutcome? {
        log.showInFinder() ? nil : .failed(tr("There is no file yet. It is written after the first recorded connection."))
    }
    public func showInMonitor(_ r: DestinationRecord) {
        monitor.search = r.destination
        navigator.open(.monitor)
    }
    /// The lines "Copy Server" copies.
    public static func serverLines(_ records: [DestinationRecord]) -> [String] { Array(Set(records.map(\.destination))).sorted() }
    /// The lines "Copy Address" copies: the addresses these places were reached at.
    public static func addressLines(_ records: [DestinationRecord]) -> [String] { Array(Set(records.flatMap(\.addresses))).sorted() }
    /// The lines "Copy Program and Server" copies.
    public static func programAndServerLines(_ records: [DestinationRecord]) -> [String] { records.map { "\(AppName.of($0.processPath)) → \($0.destination)" } }
}
