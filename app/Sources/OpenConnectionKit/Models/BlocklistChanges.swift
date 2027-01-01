import Foundation
import PolicyCore

/// What a blocklist takes from a drop, and when removing one cannot be taken back.
@MainActor enum BlocklistChanges {
    /// Only a list the person keeps themselves takes a drop. One that comes from an address or a file of the app is read again from there,
    /// which would drop the additions, and one that is not loaded in full cannot say what it has.
    static func takesDrops(_ groupID: String, repository: RuleRepository, mirror: ConfigurationMirror) -> Bool {
        let meta = repository.groupMetadata[groupID]
        return meta?.subscriptionURL == nil && meta?.builtInID == nil && mirror.subscription(forGroup: groupID) == nil
            && mirror.partialBlocklists[groupID] == nil
    }
    /// Whether a file can be imported into a list. The next update of one that the service fetches would drop what the file brought.
    static func takesFiles(_ groupID: String, mirror: ConfigurationMirror) -> Bool { mirror.subscription(forGroup: groupID) == nil }
    /// The dropped sites as one list of lines, and each dropped text file as it is. Apps and rules are of no use here.
    static func data(from items: [Carried]) throws -> [Data] {
        let sites = items.flatMap(\.sites)
        let files = try items.compactMap(\.file).map { url in
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            return try Data(contentsOf: url)
        }
        return (sites.isEmpty ? [] : [Data(sites.joined(separator: "\n").utf8)]) + files
    }
    /// Removes a list or a group of rules. One that the service fetches from the web is taken from the service as well, which would otherwise make
    /// it again with its next update, without its name.
    static func remove(
        _ groupID: String, withRules: Bool, as name: String, saying text: String, from mirror: ConfigurationMirror, history: ChangeHistory
    ) async throws {
        guard let online = mirror.subscription(forGroup: groupID) else {
            return try history.perform(name, saying: text) { try mirror.repository.deleteGroup(groupID, deleteRules: withRules) }
        }
        try await mirror.removeSubscription(online, deleteRules: withRules)
        // With its entries kept, the list is still there and only stops updating.
        if withRules { history.say(text) }
    }
    /// Why removing a list has to be asked about first. Nothing for one that Undo brings back whole.
    enum NoWayBack { case partlyLoaded, tooLong }
    static func noWayBack(_ groupID: String, repository: RuleRepository, mirror: ConfigurationMirror) -> NoWayBack? {
        noWayBack(
            entries: repository.rules(inGroup: groupID).count, notLoaded: mirror.partialBlocklists[groupID],
            isPaused: mirror.pausedLists.contains(groupID))
    }
    static func noWayBack(entries: Int, notLoaded: Int?, isPaused: Bool = false) -> NoWayBack? {
        if notLoaded != nil || isPaused { return .partlyLoaded }
        return entries > ChangeHistory.largest ? .tooLong : nil
    }
}

extension RuleRepository {
    /// Whether a person's own rules can go into a group. The next update of one that the service fetches would drop them.
    func takesRules(_ groupID: String) -> Bool { (link as? ConfigurationMirror).map { BlocklistChanges.takesFiles(groupID, mirror: $0) } ?? true }
    /// The groups a rule can be put into, in the order the pages show them. `current` is where the rule is already, and it may stay there.
    func groupsTakingRules(besides current: String? = nil) -> [RuleGroup] { shownRuleGroups.filter { $0.id == current || takesRules($0.id) } }
}
