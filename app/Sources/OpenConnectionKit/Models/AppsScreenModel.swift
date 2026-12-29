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

/// The Apps page: every app that used the network, what it may do, and the places it talked to.
@MainActor @Observable public final class AppsScreenModel {
    public private(set) var standings: [String: AppStanding] = [:]
    public private(set) var placeStatuses: [String: DestinationStatus] = [:]
    public var problem: String?
    /// What the app on the right does since its latest update; nil when no update of it was seen.
    public private(set) var sinceUpdate: ProgramActivityRow?
    /// Reads a program's signature. Set by tests, which have no programs to read.
    @ObservationIgnored var readSignature: (String) async -> CodeSignatureInfo? = { await CodeSignatureInfo.load(path: $0) }
    private var subjects: [String: AppSubject] = [:]
    private let log: DestinationLog
    private let repository: RuleRepository
    private let settings: SettingsStore
    private let simulation: Simulation
    private let monitor: MonitorScreenModel
    private let clock: any WallClock

    public init(
        log: DestinationLog, repository: RuleRepository, settings: SettingsStore, simulation: Simulation, monitor: MonitorScreenModel,
        clock: any WallClock
    ) {
        self.log = log
        self.repository = repository
        self.settings = settings
        self.simulation = simulation
        self.monitor = monitor
        self.clock = clock
    }

    public var entries: [AppEntry] { AppEntry.entries(of: log.records) }
    public func entry(_ path: String) -> AppEntry? {
        AppEntry.entries(of: log.records.filter { $0.processPath == path }).first
    }
    public func subject(of path: String) -> AppSubject { subjects[path] ?? AppSubject(path: path) }

    /// The apps the list shows. Before the first evaluation an app has no standing, and then only "All" shows it.
    public func visible(_ entries: [AppEntry], filter: AppsFilter, search: String) -> [AppEntry] {
        entries.filter { e in
            if let wanted = filter.access, standings[e.path]?.access != wanted { return false }
            return e.matches(search)
        }
    }
    /// Apps first seen in the last day, newest first. Empty while everything is new, because then the word says nothing.
    public func newApps(within seconds: TimeInterval = 86_400) -> [AppEntry] {
        let all = entries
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
        return "\(log.records.count)|\(repository.rules.count)|\(changes)|\(choice)|\(groups)"
    }
    /// Keeps the standings current until cancelled.
    public func keepFresh(showing path: String?) async {
        while !Task.isCancelled {
            await evaluate(showing: path)
            try? await clock.sleep(for: 5)
        }
    }
    /// Works out every app's standing, and the status of the places of the app that shows on the right.
    public func evaluate(showing path: String?) async {
        let entries = entries
        for e in entries where subjects[e.path] == nil { subjects[e.path] = AppSubject(path: e.path, signature: await readSignature(e.path)) }
        let configuration = repository.configuration
        let profile = repository.activeProfileID
        let apple = settings.settings.general.allowApplePrograms
        let now = repository.now
        let known = subjects
        let names = repository.groupMetadata.mapValues(\.name)
        let list = entries.map { known[$0.path] ?? AppSubject(path: $0.path) }
        let places = entries.first { $0.path == path }?.places ?? []
        let result = await Task.detached(priority: .userInitiated) {
            (
                AppStanding.evaluate(list, configuration: configuration, profileID: profile, allowApplePrograms: apple, at: now),
                DestinationStatus.evaluate(places, configuration: configuration, profileID: profile, groupNames: names, subjects: known, at: now)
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

    // MARK: actions

    /// nil goes back to the general choice.
    public func setAccess(_ access: AppAccess?, for path: String) {
        act { try repository.setAccess(access, for: subject(of: path), pathOnly: settings.settings.alert.preferPathBasedRules) }
    }
    public func allow(_ place: DestinationRecord) { act { try repository.allow(place, inProfile: nil) } }
    public func block(_ place: DestinationRecord) { act { try repository.blockForProgram(place) } }
    public func blockForEveryApp(_ place: DestinationRecord) { act { try repository.blockSite(place.destination) } }
    private func act(_ change: () throws -> Void) {
        do {
            try change()
            changes += 1
            simulation.refresh()
            problem = nil
        } catch { problem = ServiceText.describe(error: error) }
    }
}
