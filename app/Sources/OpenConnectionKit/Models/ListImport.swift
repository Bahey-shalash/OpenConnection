import Foundation
import PolicyCore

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
    private func entries(in data: Data, for groupID: String) throws -> (incoming: RuleList, present: Set<String>) {
        let parsed = try BlocklistParser.parse(data, isPublicSuffix: RegistrableDomain.isPublicSuffix)
        guard !parsed.domains.isEmpty else { throw StoreError.invalid(tr("This file has no name to block, so nothing was changed.")) }
        return (BlocklistParser.rules(from: parsed, groupID: groupID), Set(rules(inGroup: groupID).map(\.id)))
    }
    func listImportPlan(_ data: Data, into groupID: String) throws -> ListImportPlan {
        let (incoming, present) = try entries(in: data, for: groupID)
        let named = Set(incoming.map(\.id))
        return ListImportPlan(
            now: present.count, inFile: named.count, new: named.subtracting(present).count, missing: present.subtracting(named).count)
    }
    /// Adds the file's entries to a list and keeps the ones it has. Returns how many were new.
    @discardableResult func addEntries(_ data: Data, to groupID: String) throws -> Int {
        try guardEditing()
        let (incoming, present) = try entries(in: data, for: groupID)
        var seen = present
        let new = incoming.filter { seen.insert($0.id).inserted }
        _ = try add(Array(new), approved: !settings.advanced.markNewBlocklistEntriesUnapproved)
        return new.count
    }
}
