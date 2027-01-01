import AgentClient
import Clocks
import Foundation
import PolicyCore
import PolicyWire

/// Settings and app-only metadata stored in the service's opaque settings object. The service keeps it encrypted and
/// versioned and never reads it. Usage numbers are not stored here (the service counts them) and blocklist entries
/// carry no metadata, which keeps the object far below the 256 KiB limit.
struct SettingsEnvelope: Codable {
    struct CompactRule: Codable, Equatable {
        var created: Date
        var modified: Date
        var approved: Bool
    }
    /// The only schema this build reads and writes.
    static let schemaVersion = 1
    var schema = Self.schemaVersion
    var settings: AppSettings
    var groups: [String: GroupMetadata]
    var rules: [String: CompactRule]
    /// The latest temporary rules that ran out, offered under Suggestions. They are kept here so that the next start of the app has them from a place
    /// no other program can write: one more click makes such a rule permanent.
    var expiredRules: [Rule]?

    /// The latest of these rules, oldest first, up to 32 KiB, so that a few long ones never keep the settings from being saved.
    static func latest(_ rules: [Rule]) -> [Rule]? {
        var room = 32 * 1024
        let kept = rules.reversed().prefix {
            room -= (try? JSONEncoder().encode($0))?.count ?? .max / 2
            return room >= 0
        }
        return kept.isEmpty ? nil : kept.reversed()
    }
    /// Throws for another schema too: writing such settings back would drop what this build does not know.
    static func decode(_ data: Data) throws -> SettingsEnvelope {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        let envelope = try d.decode(SettingsEnvelope.self, from: data)
        guard envelope.schema == schemaVersion else { throw CocoaError(.coderReadCorrupt) }
        return envelope
    }
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
    /// With the notes on as many rules as fit. The service takes no larger object, and the settings must still get there. What still waits for a
    /// look is noted first, then what changed last: a rule without a note counts as looked at and old.
    func encoded(within maximum: Int) throws -> Data {
        // Room stays for what another client writes into the same object, or a setting that grows.
        let limit = maximum - 16 * 1024
        var data = try encoded()
        guard data.count > limit else { return data }
        let order = rules.sorted { a, b in
            a.value.approved != b.value.approved ? !a.value.approved : (a.value.modified, a.key) > (b.value.modified, b.key)
        }
        var trimmed = self
        trimmed.rules = [:]
        let bare = try trimmed.encoded().count
        var count = order.count
        while data.count > limit, count > 0 {
            // The notes are about one size, so this lands under the limit in a step or two.
            let each = max(1, (data.count - bare) / count)
            count = max(0, count - (data.count - limit) / each - 1)
            trimmed.rules = Dictionary(uniqueKeysWithValues: order.prefix(count).map { ($0.key, $0.value) })
            data = try trimmed.encoded()
        }
        return data
    }
    /// The service has never stored settings (an empty object, or nothing).
    static func isEmpty(_ data: Data) -> Bool { data.isEmpty || data == Data("{}".utf8) }
}
extension SettingsEnvelope {
    /// The command line tool writes single preferences, so a service set up without the app holds an object with only those.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? Self.schemaVersion
        settings = try c.decode(AppSettings.self, forKey: .settings)
        groups = try c.decodeIfPresent([String: GroupMetadata].self, forKey: .groups) ?? [:]
        rules = try c.decodeIfPresent([String: CompactRule].self, forKey: .rules) ?? [:]
        expiredRules = try? c.decodeIfPresent([Rule].self, forKey: .expiredRules)
    }
}

/// Keeps the settings object in step with the service: reads it into the settings store and the repository, and pushes local changes
/// after a short delay. Owned by the mirror, whose backend it uses.
@MainActor final class ServiceSettingsSync {
    static var unreadableMessage: String {
        tr(
            """
            The service holds settings this version of OpenConnection cannot read, so they were left as they are. \
            Settings changed here are not sent to the service.
            """)
    }
    /// The revision of the service's settings object last read or written.
    var knownRevision: UInt64 = 0
    /// The scheduled push, from `schedule()` until it has run. While it is set a change made elsewhere is not read over the local edit it would send.
    private(set) var task: Task<Void, Never>?
    /// The service's settings envelope could not be decoded. Local settings are then never pushed over it.
    private(set) var envelopeUnreadable = false
    /// Goes up with every scheduled or cancelled push, so that an older one knows it was overtaken.
    private var latest = 0
    private let inFlight = AsyncTurnstile()
    /// What the last save that failed made the page say. The next save of a change takes it away.
    private var said: String?
    /// A setting went back with that failure, so saving the rest later does not make it untrue.
    private var settingWentBack = false
    /// A save did not get through. The settings went back, but a name or a note on a new rule is only here now, so it is sent again with the next poll.
    private var notesWait = false
    /// A service that cannot save for long is not asked with every poll: the pause doubles, up to ten minutes.
    private var pause: TimeInterval = 0
    private var nextTry: TimeInterval = 0
    /// The push on its way is such a second try, or follows a cleanup of the app's own: nothing the person did, so they hear nothing of it.
    private var isSecondTry = false
    private weak var mirror: ConfigurationMirror?
    private let repository: RuleRepository
    private let settings: SettingsStore
    private let clock: any WallClock

    init(mirror: ConfigurationMirror, repository: RuleRepository, settings: SettingsStore, clock: any WallClock) {
        self.mirror = mirror
        self.repository = repository
        self.settings = settings
        self.clock = clock
    }
    var pushInFlight: Bool { inFlight.busy }

    /// The connection dropped: a push that was scheduled cannot go out, and what only this app holds goes once the service is back.
    func suspend() {
        if task != nil { notesWait = true }
        cancelScheduled()
    }
    /// Drops a scheduled push: the connection is gone or going.
    func cancelScheduled() {
        latest += 1
        isSecondTry = false
        task?.cancel()
        task = nil
    }
    /// Gives a service that holds no settings yet its first ones.
    func seed() {
        mirror?.applying { settings.settings = settings.firstServiceSettings }
        schedule()
    }
    func forgetUnreadable() { envelopeUnreadable = false }

    func apply(_ snap: SettingsSnapshot) {
        knownRevision = snap.revision
        if SettingsEnvelope.isEmpty(snap.data) {
            envelopeUnreadable = false
            return
        }
        guard let envelope = try? SettingsEnvelope.decode(snap.data) else {
            // Written by another version. Pushing the local copy would replace it, so settings stay local until detach.
            envelopeUnreadable = true
            mirror?.syncMessage = Self.unreadableMessage
            return
        }
        envelopeUnreadable = false
        mirror?.applying {
            settings.settings = envelope.settings
            repository.expiredTemporary = envelope.expiredRules ?? []
            for (id, meta) in envelope.groups where repository.groups.contains(where: { $0.id == id }) { repository.groupMetadata[id] = meta }
            for (id, meta) in envelope.rules where repository.rule(id) != nil {
                var m = repository.ruleMetadata[id] ?? RuleMetadata(createdAt: meta.created)
                m.createdAt = meta.created
                m.modifiedAt = meta.modified
                m.approved = meta.approved
                repository.ruleMetadata[id] = m
            }
        }
    }

    /// Reads the service's settings if they moved on. A save of ours that is on its way is waited for: until it is answered there is nothing to
    /// compare their revision with. A save that is only scheduled settles it by itself: it is refused if they moved.
    func readIfMoved() async {
        await inFlight.waitForTurn()
        guard task == nil, !pushInFlight, let backend = mirror?.backend, let snap = try? await backend.settingsSnapshot() else { return }
        // Again after the wait: a setting changed meanwhile is not overwritten, an answer older than our own save is dropped, and one that comes
        // after the disconnect does not belong on the local file.
        guard mirror?.isRemote == true, task == nil, !pushInFlight, snap.revision > knownRevision else { return }
        apply(snap)
    }

    /// The service answers again: what a failed save left behind goes now.
    func sendWaitingNotes() { if notesWait, task == nil, clock.uptime() >= nextTry { schedule(isSecondTry: true) } }
    /// For notes on a cleanup of the app's own. A change of the person that waits to be saved is still reported.
    func scheduleQuietly() { schedule(isSecondTry: task == nil || isSecondTry) }
    func schedule(isSecondTry: Bool = false) {
        guard !envelopeUnreadable else { return }
        self.isSecondTry = isSecondTry
        latest += 1
        task?.cancel()
        let mine = latest
        task = Task { [weak self, clock] in
            try? await clock.sleep(for: 0.4)
            guard !Task.isCancelled else { return }
            // On a task of its own: a newer change cancels this one, and a save that is on its way must still hear the answer. Without the
            // revision it gets, the next save is refused and the newer change dropped.
            await Task {
                await self?.perform()
                // Cleared before anyone who waited for this save looks. A newer `schedule()` owns `task` by now.
                if self?.latest == mine { self?.task = nil }
            }.value
        }
    }
    /// Sends settings and metadata to the service now, replacing any scheduled push. On a revision conflict the service's copy wins.
    func pushNow() async {
        cancelScheduled()
        await perform()
    }
    /// The push itself. Nothing cancels it once it has started: the service may have stored what it sent.
    private func perform() async {
        let mine = latest
        let isSecondTry = isSecondTry
        await inFlight.waitForTurn()
        // Looked up after the wait: the connection may have gone meanwhile.
        guard let mirror, mirror.isRemote, let backend = mirror.backend, !envelopeUnreadable else { return }
        inFlight.enter()
        defer { inFlight.leave() }
        do {
            let data = try envelope().encoded(within: ConfigurationWire.maximumSettingsBytes)
            let revs = try await backend.pushSettings(SettingsChange(expectedRevision: knownRevision, data: data))
            guard mirror.isRemote else { return }
            knownRevision = revs.settingsRevision
            (notesWait, pause, nextTry) = (false, 0, 0)
            if !isSecondTry || !settingWentBack {
                if let said, mirror.syncMessage == said { mirror.syncMessage = nil }
                said = nil
            }
            if !isSecondTry { mirror.onAnswer(nil) }
            await mirror.settingsWereWritten(serviceRevision: revs.revision)
        } catch {
            // Gone back to the local file meanwhile: nothing of the service belongs on it.
            guard mirror.isRemote else { return }
            if case AgentClientError.service(.revisionConflict(_)) = error {
                await loadAfterConflict(error, from: backend, change: mine, isSecondTry: isSecondTry)
            } else if error is CancellationError {
                // Superseded by a newer push; that one reports its own result.
            } else {
                // Somebody who may not save settings is not helped by a second try.
                if case AgentClientError.service(let reason) = error { notesWait = reason == .storageFailure } else { notesWait = true }
                if isSecondTry {
                    pause = min(max(pause * 2, 15), 600)
                    nextTry = clock.uptime() + pause
                } else {
                    let problem = tr("Settings were not saved: %@", errorText(error))
                    say(problem)
                    mirror.onAnswer(problem)
                }
                // The switch goes back: protection must never look off or on when it is not. While the service is away there is nothing to read,
                // and its settings come back with it.
                // Not over a newer change, which is on its way.
                if let snap = try? await backend.settingsSnapshot(), mine == latest, mirror.isRemote { putBack(snap) }
            }
        }
    }
    /// Somebody else saved settings first: theirs are shown, unless the person has changed something again since.
    private func loadAfterConflict(_ error: any Error, from backend: any ConfigurationBackend, change mine: Int, isSecondTry: Bool) async {
        notesWait = true
        // A newer change is on its way. It meets the same conflict, and that is when the person hears that it went back.
        let snap = try? await backend.settingsSnapshot()
        guard mine == latest, mirror?.isRemote == true else { return }
        if !isSecondTry {
            say(snap == nil ? tr("Settings were not saved: %@", errorText(error)) : tr("Settings changed elsewhere; the service's copy was loaded."))
        }
        if let snap { putBack(snap) }
    }
    /// Shows the service's settings again after a save it did not take.
    private func putBack(_ snap: SettingsSnapshot) {
        let here = settings.settings
        apply(snap)
        if settings.settings != here { settingWentBack = true }
    }
    private func say(_ problem: String) {
        (said, settingWentBack) = (problem, false)
        mirror?.syncMessage = problem
    }
    private func envelope() -> SettingsEnvelope {
        var compact: [String: SettingsEnvelope.CompactRule] = [:]
        // What is known about the entries of a blocklist stays here: there can be hundreds of thousands.
        let ordinary = Set(repository.ordinaryRules.map(\.id))
        for (id, m) in repository.ruleMetadata where ordinary.contains(id) {
            compact[id] = .init(created: m.createdAt, modified: m.modifiedAt, approved: m.approved)
        }
        return SettingsEnvelope(
            settings: settings.settings, groups: repository.groupMetadata, rules: compact, expiredRules: SettingsEnvelope.latest(repository.expiredTemporary))
    }
}
