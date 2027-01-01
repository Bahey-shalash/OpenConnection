import Foundation
import PolicyCore
import PolicyWire

/// What importing a file into a list that already has entries would do, in numbers, so that the person can choose before it happens.
struct ListImportPlan: Equatable, Sendable {
    /// Entries the list has now, entries the file names, those of them that are new, and entries the file does not name.
    let now: Int
    let inFile: Int
    let new: Int
    let missing: Int
    /// What has to be said when a choice cannot be taken back: a very long list is not kept for Undo.
    @MainActor var undoWarning: String? {
        if new > ChangeHistory.largest { return tr("Neither choice can be undone.") }
        return new + missing > ChangeHistory.largest ? tr("Replacing cannot be undone.") : nil
    }
}

/// Lists from a file: as a new list, added to one, or in place of one.
extension RuleRepository {
    /// Makes a list of a file, named after it. Another list of that name gets a number.
    @discardableResult func importList(_ data: Data, fileName: String) throws -> (groupID: String, imported: Int, rejected: Int) {
        let stem = (fileName as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = stem.isEmpty ? tr("Unnamed List") : stem
        var name = base
        var number = 2
        while groupMetadata.values.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            name = "\(base) \(number)"
            number += 1
        }
        let result = try importBlocklist(data, name: name)
        return (result.group.id, result.imported, result.rejectedLines.count)
    }
    private static var nothingToBlock: StoreError { .invalid(tr("This file has no name to block, so nothing was changed.")) }
    private func entries(in data: Data, for groupID: String) throws -> RuleList {
        let parsed = try BlocklistParser.parse(data, isPublicSuffix: RegistrableDomain.isPublicSuffix)
        guard !parsed.domains.isEmpty else { throw Self.nothingToBlock }
        return BlocklistParser.rules(from: parsed, groupID: groupID)
    }
    func listImportPlan(_ data: Data, into groupID: String) throws -> ListImportPlan {
        let (incoming, present) = (try entries(in: data, for: groupID), rules(inGroup: groupID))
        return ListImportPlan(
            now: present.count, inFile: incoming.count, new: incoming.ids(missingIn: present).count, missing: present.ids(missingIn: incoming).count)
    }
    /// Adds the file's entries to a list and keeps the ones it has. Returns how many were new.
    @discardableResult func addEntries(_ data: Data, to groupID: String) throws -> Int { try addEntries(of: [data], to: groupID).new }
    /// The same for several files, as one change. `rejected` counts their lines that name nothing a list can block.
    func addEntries(of files: [Data], to groupID: String) throws -> (new: Int, rejected: Int) {
        try guardEditing()
        guard let group = groups.first(where: { $0.id == groupID }) else { throw StoreError.notFound }
        // One entry would take the place of all those the service has left out.
        guard link?.pausedLists.contains(groupID) != true else {
            throw StoreError.invalid(tr("This blocklist is off until you update it or restart the Mac. You can add sites after that."))
        }
        let parsed = try files.map { try BlocklistParser.parse($0, isPublicSuffix: RegistrableDomain.isPublicSuffix) }
        let names = parsed.count == 1 ? parsed[0].domains : Set(parsed.flatMap(\.domains)).sorted()
        guard !names.isEmpty else { throw Self.nothingToBlock }
        let rejected = parsed.reduce(0) { $0 + $1.rejectedLineNumbers.count }
        let incoming = BlocklistParser.rules(for: names, groupID: groupID)
        var entries = rules(inGroup: groupID)
        let new = Set(incoming.ids(missingIn: entries))
        guard !new.isEmpty else { return (0, rejected) }
        entries.append(contentsOf: incoming.filter { new.contains($0.id) })
        try setEntries(entries, of: group)
        persist()
        return (new.count, rejected)
    }

    /// From this many changed entries on, a list is sent as a whole and not entry by entry.
    static let sentWhole = 2_000

    /// Makes `entries` the entries of a blocklist, which may be new: all of them in one change, or nothing.
    func setEntries(_ entries: RuleList, of group: RuleGroup) throws {
        var candidate = policy
        let old = candidate.rules.rules(inGroup: group.id)
        let isNew = !groups.contains { $0.id == group.id }
        if isNew { candidate.groups = (candidate.groups ?? []) + [group] }
        candidate.rules.removeRules(inGroup: group.id)
        candidate.rules.append(entries)
        let (gone, new) = (old.ids(missingIn: entries), Set(entries.ids(missingIn: old)))
        var operations: [ConfigurationOperation] = isNew ? [.upsertGroup(group)] : []
        let isWhole = link?.isPartial(blocklist: group.id) != true
        let isPaused = link?.pausedLists.contains(group.id) == true
        if isWhole, isPaused || gone.count + new.count > Self.sentWhole, let names = names(giving: entries, in: group, over: old) {
            // Quotes, a comma and an escaped slash for each, and room for the rest of the change.
            let size = names.reduce(100_000) { $0 + $1.utf8.count + 4 }
            guard size < ConfigurationWire.maximumRequestBytes || !isRemote else {
                throw StoreError.invalid(tr("The lists are too long to change in one step. Split them into several files."))
            }
            operations = [.replaceNameList(group: group, names: names)]
        } else {
            operations += gone.map { .deleteRule(id: $0) } + entries.filter { new.contains($0.id) }.map { .upsertRule($0) }
        }
        try commit(candidate)
        emit(operations)
        // A name that is added again is not one the app's file dropped any more, but the person's.
        if let dropped = groupMetadata[group.id]?.droppedNames, !dropped.isEmpty, !new.isEmpty {
            let added = Set(entries.lazy.filter { new.contains($0.id) }.compactMap { $0.destination?.value })
            groupMetadata[group.id]?.droppedNames = dropped.filter { !added.contains($0) }
        }
        for id in gone { ruleMetadata.removeValue(forKey: id) }
        let approved = !settings.advanced.markNewBlocklistEntriesUnapproved
        // Nothing is written down about every entry of a long list, only that somebody has to look at it.
        if !approved || new.count <= Self.sentWhole { for id in new { ruleMetadata[id] = RuleMetadata(createdAt: now, approved: approved) } }
    }
    /// The names that make the service arrive at exactly these entries. Nil when some of them say more than a name.
    private func names(giving entries: RuleList, in group: RuleGroup, over old: RuleList) -> [String]? {
        let names = entries.compactMap { $0.destination?.value }
        var made = BlocklistParser.rules(for: names, groupID: group.id)
        made.switchOff(old.switchedOffIDs)
        return made == entries ? names : nil
    }
}

extension RuleRepository {
    /// Makes a list of a file that was picked or dropped, as one step to undo. Returns the list and what to say about it.
    func importListFile(_ url: URL, history: ChangeHistory) throws -> (groupID: String, notice: String) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let result = try history.perform(tr("Import List")) { try importList(Data(contentsOf: url), fileName: url.lastPathComponent) }
        return (result.groupID, ImportNotice.text(imported: result.imported, rejected: result.rejected))
    }
}
