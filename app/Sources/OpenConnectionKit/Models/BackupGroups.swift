import Foundation
import PolicyCore

/// What the app noted about a list it brought when a backup was made: the names it read from its file, and the build that brought them. Without
/// it a restore cannot tell a name the app dropped since from one the person added.
struct CarriedShippedList: Codable, Equatable {
    var shippedNames: [String]
    var shippedBuild: Int?
}

/// What the app keeps beside the rules of a group, through a backup and back.
extension RuleRepository {
    /// The key of `globalDefaults` with the notes on the shipped lists, by the list's name in the catalogue: the group has another identifier on
    /// another Mac.
    static let shippedListsKey = "openconnection-lists"
    var shippedListsToCarry: [String: CarriedShippedList] {
        var lists: [String: CarriedShippedList] = [:]
        for group in blocklists {
            guard let note = groupMetadata[group.id], let id = note.builtInID, let names = note.shippedNames else { continue }
            lists[id] = CarriedShippedList(shippedNames: names, shippedBuild: note.shippedBuild)
        }
        return lists
    }
    /// Empty for a file of an earlier version.
    func carriedShippedLists(in result: LSBackupImportResult) -> [String: CarriedShippedList] {
        guard let object = result.globalDefaults[Self.shippedListsKey] else { return [:] }
        return (try? JSONDecoder().decode([String: CarriedShippedList].self, from: object.jsonData)) ?? [:]
    }

    /// What the app notes beside the rules of a group that a restore brings. A backup holds no more than its name and description, and what
    /// `carried` says of the shipped lists.
    func described(_ group: RuleGroup, restoring restored: RuleList? = nil, carried: [String: CarriedShippedList] = [:]) -> GroupMetadata {
        // A list that came with the app has another identifier on another Mac, and the same name.
        let held =
            groupMetadata[group.id] != nil ? group.id : groupMetadata.first { $0.value.builtInID != nil && $0.value.name == group.name }?.key
        var note = held.flatMap { groupMetadata[$0] } ?? GroupMetadata(name: group.id, kind: group.isBlocklist ? .imported : .local)
        if let restored, let held {
            let back = Set(restored.rules(inGroup: group.id).compactMap { $0.destination?.value })
            if let file = note.builtInID.flatMap({ carried[$0] }) {
                // The list is again as the file has it, so the next start goes on from what the app had read then.
                (note.shippedNames, note.shippedBuild) = (file.shippedNames, file.shippedBuild)
                note.droppedNames = note.droppedNames.map { Set($0).subtracting(back.subtracting(file.shippedNames)).sorted() }
            } else if let read = note.shippedNames {
                note.shippedNames = namesRead(read, dropped: note.droppedNames ?? [], from: held, bringing: back)
            }
        }
        if let name = group.name { note.name = name }
        if let details = group.descriptionText { note.details = details }
        if let url = onlineLists[group.id] { (note.kind, note.subscriptionURL) = (.subscribed, url) }
        return note
    }
    /// The next start has to make a restored list match the app's file again, while what the person had removed by then stays removed.
    /// Names the file gained since the save go with the restore: forgetting that they were read lets them come again. Names it dropped
    /// since come back with it: noting them as read lets them go again. Any other name that comes back is one the person added, and so is a
    /// dropped one that is in the list now.
    private func namesRead(_ read: [String], dropped: [String], from held: String, bringing back: Set<String>) -> [String] {
        let now = Set(rules(inGroup: held).compactMap { $0.destination?.value })
        let lost = now.subtracting(back)
        return read.filter { !lost.contains($0) } + back.intersection(dropped).subtracting(now).subtracting(read).sorted()
    }
    /// On another Mac nothing tells that a list is the person's own list of sites, which "Block for Every App" looks for, but its name and that
    /// it came with a description. A list from a file has none. Nil when `notes` have an own list already: a second one would show nowhere.
    func ownList(among groups: [RuleGroup], notes: [String: GroupMetadata]) -> String? {
        let named = groups.filter { $0.isBlocklist && (notes[$0.id]?.name ?? $0.name) == Self.myBlocklistName }
        guard !named.contains(where: { notes[$0.id]?.kind == .local }) else { return nil }
        let online = onlineLists
        let new = named.filter { groupMetadata[$0.id] == nil && online[$0.id] == nil && $0.descriptionText?.isEmpty == false }
        return (new.first { $0.descriptionText == tr("Sites you blocked for every app.") } ?? new.first)?.id
    }
    /// The group with the name and description the pages show, for a backup: they live beside the rules, not in them.
    func named(_ group: RuleGroup) -> RuleGroup {
        guard let note = groupMetadata[group.id] else { return group }
        var result = group
        result.name = note.name
        if !note.details.isEmpty { result.descriptionText = note.details }
        return result
    }
}
