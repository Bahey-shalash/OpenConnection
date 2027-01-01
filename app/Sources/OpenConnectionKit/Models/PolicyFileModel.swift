import FileSystemPort
import Foundation
import Observation
import PolicyCore
import PolicyWire

/// What approving a policy file would do, worked out for the lists in force at one moment.
public struct PolicyFileReview: Sendable {
    let url: URL
    let folder: PolicyFolder
    let plan: PolicyFilePlan
    /// Stands for exactly this change (`PolicyFilePlan.approvalCode`).
    let code: String
    /// Listed names that an allow rule covers too, so they may get through.
    let alsoAllowed: [String]
    /// Sites that programs reached in the last week and that the change blocks; nil when there is no history to look at.
    let recentlyUsed: [String]?
    /// Whether the history of that week was read to its end.
    let readWholeHistory: Bool

    var canApprove: Bool { folder.file.mode == .enforce && !plan.isEmpty }
    /// The lines of the lists that were not used.
    var unusedLines: [String] { plan.lists.flatMap { change in change.list.rejectedLines.map { "\(change.list.source.path): \($0)" } } }
}

/// Blocklists kept as text files in a folder: look at what they would change, approve exactly that, go back, and write the lists in force
/// as such a folder. The same files, checks and approval as `openconnection policy-file`.
@MainActor @Observable public final class PolicyFileModel {
    enum Page { case chooseFile, review, finished }
    private(set) var page = Page.chooseFile
    private(set) var review: PolicyFileReview?
    private(set) var busy = false
    /// The change is being made, which cannot be called off.
    private(set) var approving = false
    private(set) var problem: String?
    /// The person agreed that something blocked now gets through. Off for every review.
    var agreesToUnblock = false
    /// The file that goes back to the lists before the last approval.
    private(set) var previous: URL?
    /// What the lists before the last approval were called. A policy file cannot say it, so going back takes it from here.
    private var previousNotes: [String: GroupMetadata] = [:]

    private let mirror: ConfigurationMirror
    private let feed: MonitorFeed
    /// Counts the resets, so that what was under way before one says nothing after it.
    private var generation = 0

    init(mirror: ConfigurationMirror, feed: MonitorFeed) {
        self.mirror = mirror
        self.feed = feed
    }

    var mayApprove: Bool { review.map { $0.canApprove && (!$0.plan.weakens || agreesToUnblock) } == true && !busy }

    func reset() {
        // A change that is being made cannot be called off, so it keeps the model until it is done.
        if !approving { (generation, busy) = (generation + 1, false) }
        page = .chooseFile
        review = nil
        problem = nil
        (previous, previousNotes) = (nil, [:])
        agreesToUnblock = false
    }

    /// Reads the file and its lists and works out what they would change. Changes nothing.
    func open(_ url: URL) async {
        await work { backend in try await self.look(at: url, backend) }
    }

    /// Makes the change that was looked at, after writing the lists it replaces beside the file. When a file or the lists in force changed
    /// since, nothing is done and the new comparison is shown instead.
    func approve() async {
        guard let approved = review, mayApprove else { return }
        approving = true
        defer { approving = false }
        await work { backend in
            try self.mirror.repository.guardEditing()
            await self.mirror.flushOperations()
            let snapshot = try await Self.wholeSnapshot(backend)
            let folder = try await Self.read(approved.url)
            let plan = try folder.plan(for: snapshot.configuration)
            guard try plan.approvalCode() == approved.code else {
                try await self.look(at: approved.url, backend)
                throw StoreError.invalid(tr("A file or the lists in use changed since you looked. This is the change as it is now."))
            }
            guard let change = try plan.change(of: snapshot.revision) else {
                throw StoreError.invalid(tr("The lists are too long to change in one step. Split them into several files."))
            }
            let managed = (snapshot.configuration.policy.groups ?? []).filter(PolicyFilePlan.isManaged).map(\.id)
            let replaced = try PolicyFile.exporting(managed, of: snapshot.configuration, isPublicSuffix: RegistrableDomain.isPublicSuffix)
            try await Self.write(replaced, as: PolicyFolder.previousPath, in: approved.url.deletingLastPathComponent(), replacing: true)
            let (repository, back) = (self.mirror.repository, approved.url == self.previous ? self.previousNotes : [:])
            self.previousNotes = repository.groupMetadata.filter { managed.contains($0.key) }
            _ = try await backend.apply(change)
            await self.mirror.reloadConfiguration()
            for (id, note) in back where !managed.contains(id) { repository.updateGroupMetadata(id) { $0 = note } }
            // Saved also without that, or a later list would be called like the one that had its place.
            repository.persist()
            repository.onReplaced()
            self.previous = approved.url.deletingLastPathComponent().appendingPathComponent(PolicyFolder.previousPath)
            self.page = .finished
        }
    }

    /// Shows what going back would change. It is approved like any other file.
    func goBack() async {
        guard let previous else { return }
        await open(previous)
    }

    /// Writes blocklists as `policy.json` with one text file for each. A file that is there already is never replaced. Returns what the files
    /// cannot say, or nil when nothing was written.
    func export(_ lists: Set<String>, to folder: URL) async -> [String]? {
        var losses: [String]?
        await work { backend in
            let snapshot = try await Self.wholeSnapshot(backend)
            let export = try PolicyFile.exporting(
                Array(lists), of: snapshot.configuration,
                titles: Dictionary(
                    uniqueKeysWithValues: lists.map { ($0, self.mirror.repository.groupMetadata[$0]?.name ?? self.mirror.repository.groupName($0)) }),
                isPublicSuffix: RegistrableDomain.isPublicSuffix)
            try await Self.write(export, as: "policy.json", in: folder, replacing: false)
            losses = export.losses
        }
        return losses
    }

    private func work(_ body: @MainActor (any ConfigurationBackend) async throws -> Void) async {
        guard !busy else { return }
        guard case .remote(let backend) = mirror.state else {
            problem = tr("Connect the background service first.")
            return
        }
        busy = true
        problem = nil
        let started = generation
        var failure: String?
        do { try await body(backend) } catch let error as FolderFileError { failure = error.description } catch let error as PolicyFileError {
            failure = tr("The policy file cannot be used:") + "\n" + error.description
        } catch { failure = errorText(error) }
        guard started == generation else { return }
        (problem, busy) = (failure, false)
    }

    private func look(at url: URL, _ backend: any ConfigurationBackend) async throws {
        let started = generation
        let snapshot = try await Self.wholeSnapshot(backend)
        let history = await recentHosts()
        let compared = try await Self.compare(url, with: snapshot, history: history, now: mirror.clock.now())
        guard started == generation else { return }
        review = compared
        agreesToUnblock = false
        page = .review
    }

    /// Every list with its entries. One that the service left out would be written, or compared, as an empty list.
    private static func wholeSnapshot(_ backend: any ConfigurationBackend) async throws -> ConfigurationSnapshot {
        let snapshot = try await backend.snapshot(with: .all)
        guard snapshot.pausedLists?.isEmpty != false else { throw BackupError.refused(RuleRepository.pausedListsMessage) }
        return snapshot
    }

    /// The sites reached in the last week, as far as they are looked at, and whether that is all of them. Nil without a history.
    private func recentHosts() async -> (hosts: [String], whole: Bool)? {
        guard let source = feed.trafficSource else { return nil }
        var hosts: [String] = []
        let page = 1000
        var whole = false
        // One row beyond what is looked at tells whether anything is left.
        for offset in 0...5 where !whole {
            var query = TrafficDestinationsQuery(limit: offset < 5 ? page : 1, offset: offset * page)
            query.windowSeconds = 7 * 86_400
            query.outcome = .allowed
            guard let rows = try? await source.destinations(query) else { return nil }
            if offset < 5 { hosts += rows.map(\.host) }
            whole = rows.count < query.limit
        }
        return (Array(Set(hosts)).sorted(), whole)
    }

    // MARK: away from the main thread, because a list can hold hundreds of thousands of names

    private nonisolated static func read(_ url: URL) async throws -> PolicyFolder {
        let folder = url.deletingLastPathComponent().path
        return try PolicyFolder(FolderFiles.read(url.lastPathComponent, below: folder), isPublicSuffix: RegistrableDomain.isPublicSuffix) {
            try FolderFiles.read($0, below: folder)
        }
    }
    private nonisolated static func compare(
        _ url: URL, with snapshot: ConfigurationSnapshot, history: (hosts: [String], whole: Bool)?, now: Date
    ) async throws -> PolicyFileReview {
        let folder = try await read(url)
        let plan = try folder.plan(for: snapshot.configuration)
        return PolicyFileReview(
            url: url, folder: folder, plan: plan, code: try plan.approvalCode(),
            alsoAllowed: Array(Set(try plan.allowedNames(in: snapshot.configuration, now: now).map(\.name))).sorted(),
            recentlyUsed: try history.map {
                try plan.newlyBlocked(among: $0.hosts, in: snapshot.configuration, profile: snapshot.activeProfileID, now: now)
            }, readWholeHistory: history?.whole ?? false)
    }
    private nonisolated static func write(_ export: PolicyFile.Export, as path: String, in folder: URL, replacing: Bool) async throws {
        let files = export.files(as: path)
        for file in files where !replacing {
            if try FolderFiles.exists(file.path, in: folder.path) {
                throw StoreError.invalid(tr("There is a file “%@” already. Choose another folder.", file.path))
            }
        }
        for file in files { try FolderFiles.write(file.data, as: file.path, in: folder.path, replacing: replacing) }
    }
}

/// Files dropped on the rules. They are looked at one after the other, and the ones that cannot hold rules are named once that is done.
struct RuleFileDrop: Equatable {
    private var waiting: [URL] = []
    private var others: [URL] = []
    mutating func add(_ files: [URL]) {
        for url in files { url.pathExtension.lowercased() == "json" ? waiting.append(url) : others.append(url) }
    }
    mutating func next() -> URL? { waiting.isEmpty ? nil : waiting.removeFirst() }
    /// What there is to say about the other files. Said once.
    @MainActor mutating func problem() -> String? {
        defer { others = [] }
        let why = tr("This file holds no rules.")
        return others.isEmpty ? nil : others.map { tr("Could not import %@: %@", $0.lastPathComponent, why) }.joined(separator: "\n")
    }
}

/// A file of rules, as "Export Rules" writes one.
public enum RuleFile {
    /// The rules of a file, or nil when it holds none: then it may be a policy file.
    public static func rules(at url: URL) -> [Rule]? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url), let rules = try? decoder.decode([Rule].self, from: data), !rules.isEmpty else { return nil }
        return rules
    }
}
