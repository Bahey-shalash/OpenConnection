import AgentClient
import Foundation
import PolicyCore
import PolicyWire

/// An edit on its way to the service. What the app wrote down about it at once (names, what was looked at, the settings of a restored file) goes along,
/// because a refusal takes that back as well.
struct PendingEdit {
    let operations: [ConfigurationOperation]
    /// What was written down before the edit. Nil for one that writes nothing down.
    let before: RuleRepository.Notes?
    /// The app made it, not the person: it is sent alone, and nobody is told when the service refuses it.
    let isCleanup: Bool
    /// What was written down once the edit was complete, which is after its operations were queued.
    var after: RuleRepository.Notes?
    /// The revision it was sent against when no answer came. The service holds the edit if its rules have moved on from there.
    var unansweredSince: UInt64?
}

extension ConfigurationMirror {
    /// Runs an edit that nobody asked for. Every open app deletes ended rules, also the one of a person who may not, and only one is first.
    func cleanUp<Result>(_ edit: () throws -> Result) rethrows -> Result {
        isCleaningUp = true
        defer { isCleaningUp = false }
        return try edit()
    }
    /// Whatever was written down until now belongs to the last edit. Called before anything else can happen.
    func completeLastEdit(with notes: RuleRepository.Notes) {
        guard let last = pendingOps.indices.last, pendingOps[last].after == nil else { return }
        pendingOps[last].after = notes
    }
    /// The service refused these edits, or did not answer and may hold them. Everything queued behind them goes too, because it was made on top of them.
    /// A cleanup takes nothing with it: what is queued behind it does not build on it.
    func dropEdits(_ sent: [PendingEdit], after error: any Error) {
        var sent = sent
        // Only an answer of the service says for certain that it did not take them.
        if case AgentClientError.service = error {} else { for i in sent.indices { sent[i].unansweredSince = knownRevision } }
        guard !sent.contains(where: \.isCleanup) else { return refusedEdits += sent }
        refusedEdits += sent + pendingOps
        pendingOps = []
        // A profile that was chosen as part of the edit, as when the active one is deleted, is not asked for either.
        if refusedEdits.contains(where: { repository.choseActiveProfile($0) }) { withdrawProfileRequest() }
    }
    /// The service's rules are about to be shown again: what was written down about refused edits goes back with them, and is saved like that.
    func takeBackRefusedEdits(revision: UInt64) {
        guard !refusedEdits.isEmpty else { return }
        for edit in refusedEdits.reversed() where edit.unansweredSince == nil || edit.unansweredSince == revision { repository.takeBack(edit) }
        let wereCleanups = refusedEdits.allSatisfy(\.isCleanup)
        refusedEdits = []
        guard !serviceAway else { return }
        if wereCleanups { settingsSync.scheduleQuietly() } else { settingsSync.schedule() }
    }
}

extension RuleRepository {
    /// What the app keeps beside the rules. The service stores it apart from them, so an edit it refuses does not take this back by itself.
    struct Notes {
        let ruleMetadata: [String: RuleMetadata]
        let groupMetadata: [String: GroupMetadata]
        let expiredTemporary: [Rule]
        let activeProfileID: String?
        let settings: AppSettings
    }
    var notes: Notes {
        Notes(
            ruleMetadata: ruleMetadata, groupMetadata: groupMetadata, expiredTemporary: expiredTemporary, activeProfileID: activeProfileID, settings: settings)
    }
    /// Whether the edit switched the profile, and nobody chose another one since.
    fileprivate func choseActiveProfile(_ edit: PendingEdit) -> Bool {
        guard let before = edit.before, let after = edit.after else { return false }
        return before.activeProfileID != after.activeProfileID && after.activeProfileID == activeProfileID
    }
    /// Puts back what the edit wrote down. What was changed again since stays as it is.
    fileprivate func takeBack(_ edit: PendingEdit) {
        guard let before = edit.before, let after = edit.after else { return }
        var rules = ruleMetadata
        for id in Set(before.ruleMetadata.keys).union(after.ruleMetadata.keys) {
            let (old, new, now) = (before.ruleMetadata[id], after.ruleMetadata[id], rules[id])
            guard !Self.sayTheSame(old, new), Self.sayTheSame(now, new) else { continue }
            var note = old
            if let now {
                note?.lastUsedAt = now.lastUsedAt
                note?.useCount = now.useCount
            }
            rules[id] = note
        }
        ruleMetadata = rules
        for id in Set(before.groupMetadata.keys).union(after.groupMetadata.keys)
        where before.groupMetadata[id] != after.groupMetadata[id] && groupMetadata[id] == after.groupMetadata[id] {
            groupMetadata[id] = before.groupMetadata[id]
        }
        let (had, has) = (Set(before.expiredTemporary.map(\.id)), Set(after.expiredTemporary.map(\.id)))
        if had != has {
            let gone = before.expiredTemporary.filter { rule in !has.contains(rule.id) && !expiredTemporary.contains { $0.id == rule.id } }
            expiredTemporary = gone + expiredTemporary.filter { had.contains($0.id) || !has.contains($0.id) }
        }
        if before.settings != after.settings { settings = settings.takingBack(after.settings, to: before.settings) }
    }
    /// Apart from how often the rule was used, which no edit changes.
    private static func sayTheSame(_ a: RuleMetadata?, _ b: RuleMetadata?) -> Bool {
        a?.createdAt == b?.createdAt && a?.modifiedAt == b?.modifiedAt && a?.approved == b?.approved
    }
}

extension AppSettings {
    /// These settings with what differs between `old` and `new` as it was in `old`, except where something else was chosen since.
    fileprivate func takingBack(_ new: AppSettings, to old: AppSettings) -> AppSettings {
        func same(_ a: Any?, _ b: Any?) -> Bool { a as? NSObject == b as? NSObject }
        guard let before = try? old.savedSections(), let after = try? new.savedSections(), var result = try? savedSections() else { return self }
        for (section, value) in before {
            guard let old = value as? [String: Any], let new = after[section] as? [String: Any], var fields = result[section] as? [String: Any] else {
                if same(result[section], after[section]) { result[section] = value }
                continue
            }
            for name in Set(old.keys).union(new.keys) where !same(old[name], new[name]) && same(fields[name], new[name]) { fields[name] = old[name] }
            result[section] = fields
        }
        return (try? JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: result))) ?? self
    }
}
