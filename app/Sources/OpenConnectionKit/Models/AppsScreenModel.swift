import Clocks
import Foundation
import Observation
import PolicyCore
import PolicyWire

/// One app on the Apps page: everything it was seen doing, newest place first.
public struct AppEntry: Identifiable, Equatable, Sendable {
    public var id: String { path }
    public let path: String
    public let places: [DestinationRecord]
    public let firstSeen: Date
    public let lastSeen: Date
    public let bytes: UInt64
    public var name: String { AppName.of(path) }
    public var kind: AppName.Kind { AppName.kind(path) }

    /// Groups the recorded places by program, the most recently active program first.
    static func entries(of records: [DestinationRecord]) -> [AppEntry] {
        Dictionary(grouping: records, by: \.processPath).compactMap { path, places in
            guard let first = places.map(\.firstSeen).min(), let last = places.map(\.lastSeen).max() else { return nil }
            return AppEntry(
                path: path, places: places.sorted { ($0.lastSeen, $1.destination) > ($1.lastSeen, $0.destination) }, firstSeen: first, lastSeen: last,
                bytes: places.reduce(0) { $0 + $1.bytesSent + $1.bytesReceived })
        }.sorted { ($0.lastSeen, $1.name) > ($1.lastSeen, $0.name) }
    }
    /// Whether the search text is in the app's name, its path or one of its places.
    func matches(_ search: String) -> Bool {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return true }
        return name.localizedCaseInsensitiveContains(q) || path.localizedCaseInsensitiveContains(q)
            || places.contains { $0.destination.localizedCaseInsensitiveContains(q) }
    }
}

/// Which apps the list shows.
public enum AppsFilter: String, CaseIterable, Identifiable, Sendable {
    case all, allowed, asks, blocked
    public var id: String { rawValue }
    public var title: String { access?.title ?? tr("All") }
    var access: AppAccess? {
        switch self {
        case .all: nil
        case .allowed: .allow
        case .asks: .ask
        case .blocked: .block
        }
    }
}

/// The order of the list.
public enum AppsSort: String, CaseIterable, Identifiable, Sendable {
    case recent, name, traffic
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .recent: tr("Most Recent")
        case .name: tr("Name")
        case .traffic: tr("Most Data")
        }
    }
}

/// The Apps page: every app that used the network, what it may do, and the places it talked to.
@MainActor @Observable public final class AppsScreenModel {
    public private(set) var standings: [String: AppStanding] = [:]
    public private(set) var placeStatuses: [String: DestinationStatus] = [:]
    public var problem: String?
    /// What the person chose stays while they are on other pages.
    public var search = "" { didSet { if search != oldValue { held = nil } } }
    public var filter = AppsFilter.all { didSet { if filter != oldValue { held = nil } } }
    public var sort = AppsSort.recent { didSet { if sort != oldValue { held = nil } } }
    @ObservationIgnored public var selected: String?
    /// Apps brought here from the Finder that have not connected yet.
    public private(set) var pinned: [String] = []
    /// The order kept while the pointer is on the list, so that no row moves away under it.
    private var held: [String]?
    /// What the app on the right does since its latest update; nil when no update of it was seen.
    public private(set) var sinceUpdate: ProgramActivityRow?
    /// Reads a program's signature. Set by tests, which have no programs to read.
    @ObservationIgnored var readSignature: (String) async -> CodeSignatureInfo? = { await CodeSignatureInfo.load(path: $0) }
    private var subjects: [String: AppSubject] = [:]
    private let log: DestinationLog
    private let repository: RuleRepository
    private let settings: SettingsStore
    private let monitor: MonitorScreenModel
    private let clock: any WallClock

    public init(
        log: DestinationLog, repository: RuleRepository, settings: SettingsStore, monitor: MonitorScreenModel,
        clock: any WallClock
    ) {
        self.log = log
        self.repository = repository
        self.settings = settings
        self.monitor = monitor
        self.clock = clock
    }

    /// Grouping every recorded place was half of what Home cost while it stood open, so it is done once per change of the places.
    @ObservationIgnored private let keptEntries = Kept<Bool, [AppEntry]>()
    /// How often the places were grouped. For tests.
    var timesWorkedOut: Int { keptEntries.timesWorkedOut }
    public var entries: [AppEntry] {
        keptEntries.value {
            let seen = AppEntry.entries(of: log.records)
            let known = Set(seen.map(\.path))
            let now = repository.now
            return seen + pinned.filter { !known.contains($0) }.map { AppEntry(path: $0, places: [], firstSeen: now, lastSeen: now, bytes: 0) }
        }
    }
    /// Said under the list when the service holds more places than were read: apps, sites and data are counted in those that were.
    var cutNote: String? {
        log.isCut ? tr("Apps, sites and data are counted from the %lld places seen last.", DestinationLog.maximumRecords) : nil
    }
    @ObservationIgnored private let keptList = Kept<Bool, [AppEntry]>()
    /// How often the list was filtered and sorted. For tests.
    var timesListed: Int { keptList.timesWorkedOut }
    /// `rows` of `entries`, kept until the apps, the search, the filter, the order or a standing it asks about changes.
    var listed: [AppEntry] { keptList.value { rows(of: entries) } }
    public func entry(_ path: String) -> AppEntry? { entries.first { $0.path == path } }
    /// The places are being read again: an empty list says nothing yet.
    var isAwaitingPlaces: Bool { log.isOnItsWay }

    /// The rows of the list: filtered, searched and in the chosen order, or in the order held under the pointer.
    public func rows(of entries: [AppEntry]) -> [AppEntry] {
        let shown = visible(entries, filter: filter, search: search)
        let sorted =
            switch sort {
            case .recent: shown
            case .name: shown.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            case .traffic: shown.sorted { ($0.bytes, $1.name) > ($1.bytes, $0.name) }
            }
        guard let held else { return sorted }
        let place = Dictionary(held.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return sorted.enumerated().sorted { (place[$0.element.path] ?? held.count + $0.offset) < (place[$1.element.path] ?? held.count + $1.offset) }
            .map(\.element)
    }
    /// Keeps the rows where they are while the pointer is on them; releasing lets the order follow again.
    public func hold(_ on: Bool) { held = on ? rows(of: entries).map(\.path) : nil }

    /// Shows an app from the Finder, ready to be blocked or allowed. Returns the path of its program, or nil when it has none.
    public func show(app: String) -> String? {
        guard let path = Self.program(of: app) else {
            problem = Self.notAnApp(app)
            return nil
        }
        if !pinned.contains(path), !log.records.contains(where: { $0.processPath == path }) { pinned.append(path) }
        search = ""
        filter = .all
        held = nil
        changes += 1
        return path
    }
    /// The program inside an app from the Finder, or the program itself. nil for an app without one.
    /// By its real file, which is how a running one is reported: Safari in Applications is a link to another place.
    static func program(of app: String) -> String? {
        (app.hasSuffix(".app") ? Bundle(url: URL(fileURLWithPath: app))?.executableURL?.path : app).map(RuleDraft.programPath)
    }
    static func notAnApp(_ app: String) -> String { tr("%@ is not an app that can be run.", AppName.file(app)) }
    /// Blocks programs, whatever was allowed for single places of theirs.
    func block(_ programs: [String]) throws {
        let pathOnly = settings.settings.alert.preferPathBasedRules
        for path in programs { try repository.setAccess(.block, for: subject(of: path), pathOnly: pathOnly) }
        changes += 1
    }
    public func subject(of path: String) -> AppSubject { (subjects[path] ?? AppSubject(path: path)).recognised(as: repository.seenPrograms[path]) }

    /// The apps the list shows. Before the first evaluation an app has no standing, and then only "All" shows it.
    public func visible(_ entries: [AppEntry], filter: AppsFilter, search: String) -> [AppEntry] {
        entries.filter { e in
            if let wanted = filter.access, standings[e.path]?.access != wanted { return false }
            return e.matches(search)
        }
    }
    /// Apps first seen in the last day, newest first. Empty while everything is new, because then the word says nothing.
    public func newApps(within seconds: TimeInterval = 86_400) -> [AppEntry] {
        // An app that was only added to the list by hand never connected.
        let all = entries.filter { !$0.places.isEmpty }
        let cutoff = repository.now.addingTimeInterval(-seconds)
        guard all.contains(where: { $0.firstSeen < cutoff }) else { return [] }
        return all.filter { $0.firstSeen >= cutoff }.sorted { $0.firstSeen > $1.firstSeen }
    }

    // MARK: while the page shows

    public func appeared() { monitor.feed.watch() }
    public func disappeared() { monitor.feed.unwatch() }
    /// Counts the changes made here, so that the page shows them at once.
    private(set) var changes = 0
    /// Changes when the apps, the rules, the profile or the general choice change. Reading every rule here would cost a pass over the whole
    /// blocklists at each redraw, so a rule edited elsewhere shows with the next regular re-read.
    public var token: String {
        let g = settings.settings.general
        let groups = repository.groups.map { "\($0.id)\($0.enabled)\($0.disabledInProfiles ?? [])" }.joined()
        let choice = "\(repository.activeProfileID ?? "")|\(repository.mode.rawValue)|\(g.allowApplePrograms)"
        return "\(log.records.count)|\(pinned.count)|\(repository.rules.count)|\(changes)|\(choice)|\(groups)"
    }
    /// Keeps the standings current until cancelled. Asking the rules about every app is a pass over all of them, so it is left out while the
    /// same rules would be asked about the same apps and places; a rule with an end may run out meanwhile, hence the longest pause.
    public func keepFresh(showing path: String?) async {
        var last: (question: Question, at: Date)?
        while !Task.isCancelled {
            let question = question(showing: path)
            let now = repository.now
            if last?.question != question || abs(now.timeIntervalSince(last?.at ?? .distantPast)) >= Self.longestPause {
                last = (question, now)
                await evaluate(showing: path)
            }
            try? await clock.sleep(for: 5)
        }
    }
    static let longestPause: TimeInterval = 30
    /// What the standings follow from, without the times and amounts that change with every connection.
    private struct Question: Equatable {
        struct Place: Equatable { let key: String, address: String?, port: UInt16? }
        let apps: Set<String>, places: [Place], rules: Int, profile: String?, allowsApple: Bool, seen: [String: SeenProgram]
    }
    /// Counts how often the rules were written: comparing them would take as long as asking them.
    @ObservationIgnored private let keptRules = Kept<Bool, Void>()
    private func question(showing path: String?) -> Question {
        keptRules.value { _ = (repository.policy, repository.profiles, repository.groupMetadata) }
        let entries = entries
        let places = (entries.first { $0.path == path }?.places ?? []).map {
            Question.Place(key: $0.key, address: $0.addresses.first, port: $0.ports.first)
        }
        return Question(
            apps: Set(entries.map(\.path)), places: places.sorted { $0.key < $1.key }, rules: keptRules.timesWorkedOut, profile: repository.activeProfileID,
            allowsApple: settings.settings.general.allowApplePrograms, seen: repository.seenPrograms)
    }
    /// How often the rules were asked. For tests.
    @ObservationIgnored private(set) var timesEvaluated = 0
    /// Works out every app's standing, and the status of the places of the app that shows on the right.
    public func evaluate(showing path: String?) async {
        timesEvaluated += 1
        let entries = entries
        for e in entries where subjects[e.path] == nil { subjects[e.path] = AppSubject(path: e.path, signature: await readSignature(e.path)) }
        let configuration = repository.configuration
        let profile = repository.activeProfileID
        let apple = settings.settings.general.allowApplePrograms
        let now = repository.now
        let known = Dictionary(entries.map { ($0.path, subject(of: $0.path)) }, uniquingKeysWith: { a, _ in a })
        let names = repository.shownGroupNames
        let ranges = repository.settings.monitor.additionalLocalRanges
        let list = entries.map { known[$0.path] ?? AppSubject(path: $0.path) }
        let places = entries.first { $0.path == path }?.places ?? []
        let result = await Task.detached(priority: .userInitiated) {
            (
                AppStanding.evaluate(list, configuration: configuration, profileID: profile, allowApplePrograms: apple, at: now),
                DestinationStatus.evaluate(
                    places, configuration: configuration, profileID: profile, groupNames: names, subjects: known, localRanges: ranges, at: now)
            )
        }.value
        guard !Task.isCancelled else { return }
        standings = result.0
        placeStatuses = result.1
    }

    /// Reads what is new since the app's latest update. The service answers from its history; without one, or without an update, nothing shows.
    public func readChanges(sinceUpdateOf path: String) async {
        let reply = try? await monitor.feed.trafficSource?.newActivity(TrafficNewActivityQuery(process: path, sinceUpdate: true))
        guard !Task.isCancelled else { return }
        sinceUpdate = reply?.programs.first { $0.process == path && !$0.updates.isEmpty }
    }

    /// No window is open: what was worked out about each app goes. The page works it out again when it shows.
    func rest() {
        standings = [:]
        placeStatuses = [:]
        subjects = [:]
        sinceUpdate = nil
        keptEntries.forget()
    }

    // MARK: actions

    /// nil goes back to the general choice.
    public func setAccess(_ access: AppAccess?, for path: String) {
        act { try repository.setAccess(access, for: subject(of: path), pathOnly: settings.settings.alert.preferPathBasedRules) }
    }
    public func allow(_ place: DestinationRecord) { act { try repository.allow(place, inProfile: nil) } }
    public func block(_ place: DestinationRecord) { act { try repository.blockForProgram(place) } }
    /// The rule that decides about this app at this site alone, where the person made one.
    public func decision(on place: DestinationRecord) -> Rule? {
        placeStatuses[place.key]?.ruleID.flatMap { repository.rule($0) }.flatMap { repository.isOnly($0, about: place) ? $0 : nil }
    }
    /// The site does again what the app as a whole does.
    public func forget(_ place: DestinationRecord) {
        guard let rule = decision(on: place) else { return }
        act { try repository.delete(ruleIDs: [rule.id]) }
    }
    /// What was done is said by the strip, also when a rule still lets an app reach the site.
    public func blockForEveryApp(_ place: DestinationRecord, history: ChangeHistory) {
        act { try DNSSiteActions.block([place.destination], in: repository, history: history) }
    }
    private func act(_ change: () throws -> Void) {
        do {
            try change()
            changes += 1
            problem = nil
        } catch { problem = errorText(error) }
    }
}
