import CryptoKit
import Foundation

/// What applying a policy file to a configuration changes. The lists of a policy file are blocklist groups of their own
/// (`PolicyFilePlan.groupID`); the user's rules, online lists and other groups are never touched.
public struct PolicyFilePlan: Sendable {
    public struct ListChange: Sendable {
        public let list: PolicyFileList
        /// The group as it is to be stored. An existing one keeps its switch, its switched-off entries and the profiles the file does not name.
        public let group: RuleGroup
        public let isNew: Bool
        public let added: [String]
        public let removed: [String]
        /// Profiles that have the list now and will not.
        public let profilesLost: [String]
        public let profilesGained: [String]
        public let exceptionsAdded: [ListException]
        public let exceptionsRemoved: [ListException]
        /// Whether anything at all has to be written.
        public let isChange: Bool
    }
    public let lists: [ListChange]
    /// Lists of an earlier policy file that this one does not have.
    public let removedLists: [RuleGroup]
    public let newProfiles: [Profile]
    /// Names no blocklist blocked before, and names no blocklist blocks after (counting every blocklist that is switched on).
    public let newlyBlocked: [String]
    public let newlyUnblocked: [String]
    /// Names that more than one list of the file holds.
    public let sharedNames: Int

    public var isEmpty: Bool { !lists.contains(where: \.isChange) && removedLists.isEmpty && newProfiles.isEmpty }
    /// Whether something blocked now would get through: a name, a list in a profile, or a new exception to a list in use.
    public var weakens: Bool {
        !newlyUnblocked.isEmpty || lists.contains { !$0.isNew && (!$0.profilesLost.isEmpty || !$0.exceptionsAdded.isEmpty) }
    }

    static let groupPrefix = "policy-file:"
    static func groupID(_ list: String) -> String { groupPrefix + list }
    public static func isManaged(_ group: RuleGroup) -> Bool { group.isBlocklist && group.id.hasPrefix(groupPrefix) }

    /// - Parameter lists: the lists of `file`, in its order.
    public init(_ file: PolicyFile, lists: [PolicyFileList], current: Configuration) throws {
        let profiles = try ProfileNames(file, current)
        let groups = current.policy.groups ?? []
        let before = NameCoverage(current.policy, groups: groups)
        let changes = try lists.map { list in
            try Self.change(list, file, profiles, existing: groups.first { $0.id == Self.groupID(list.source.id) }, names: before.names)
        }
        self.lists = changes
        newProfiles = profiles.new
        removedLists = groups.filter { group in Self.isManaged(group) && !changes.contains { $0.group.id == group.id } }.sorted { $0.id < $1.id }
        let others = groups.filter { !Self.isManaged($0) }
        var after = NameCoverage(current.policy, groups: others)
        for change in changes { after.add(change.list.names, of: change.group, except: before.disabled[change.group.id] ?? []) }
        newlyBlocked = Array(Set(changes.flatMap(\.added))).filter { after.covers($0) && !before.covers($0) }.sorted()
        let gone = changes.flatMap(\.removed) + removedLists.flatMap { before.names[$0.id] ?? [] }
        newlyUnblocked = Array(Set(gone)).filter { before.covers($0) && !after.covers($0) }.sorted()
        var seen: [String: Int] = [:]
        for list in lists { for name in list.names { seen[name, default: 0] += 1 } }
        sharedNames = seen.values.count { $0 > 1 }
    }

    private static func change(
        _ list: PolicyFileList, _ file: PolicyFile, _ profiles: ProfileNames, existing: RuleGroup?, names: [String: [String]]
    ) throws -> ListChange {
        let id = list.source.id
        var group = existing ?? RuleGroup(id: groupID(id), isBlocklist: true, name: id)
        group.descriptionText = "Policy file list \(list.source.path)"
        let old = Set(group.disabledInProfiles ?? [])
        let without = Set(file.profiles.filter { !$0.value.contains(id) }.keys.compactMap { profiles.ids[$0] })
        let off = old.subtracting(profiles.ids.values).union(without)
        group.disabledInProfiles = off.isEmpty ? nil : off.sorted()
        let exceptions = file.exceptions.filter { $0.lists.contains(id) }.map { exception in
            ListException(
                id: exception.id, name: exception.domain, includesSubdomains: exception.includesSubdomains ? true : nil,
                profiles: exception.profiles.map { $0.compactMap { profiles.ids[$0] }.sorted() }, expiresAt: exception.expiresAt)
        }
        let previous = group.exceptions ?? []
        group.exceptions = exceptions.isEmpty ? nil : exceptions
        let oldNames = Set(names[group.id] ?? [])
        let newNames = Set(list.names)
        let added = newNames.subtracting(oldNames).sorted()
        let removed = oldNames.subtracting(newNames).sorted()
        let isChange =
            existing == nil || !added.isEmpty || !removed.isEmpty || off != old || previous != exceptions || existing?.descriptionText != group.descriptionText
        return ListChange(
            list: list, group: group, isNew: existing == nil, added: added, removed: removed, profilesLost: off.subtracting(old).sorted(),
            profilesGained: old.subtracting(off).sorted(), exceptionsAdded: exceptions.filter { !previous.contains($0) },
            exceptionsRemoved: previous.filter { !exceptions.contains($0) }, isChange: isChange)
    }

    /// A short text that stands for exactly this change of exactly this configuration. An apply that names it does what was looked at, or
    /// nothing when a file or the lists in force changed since.
    public func approvalCode() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        var hash = SHA256()
        func add(_ part: Data) {
            hash.update(data: Data("\(part.count):".utf8))
            hash.update(data: part)
        }
        for change in lists {
            add(try encoder.encode(change.group))
            for names in [change.list.names, change.added, change.removed] { add(PolicyFileList.text(names)) }
            add(try encoder.encode([change.exceptionsAdded, change.exceptionsRemoved]))
            add(try encoder.encode([change.profilesLost, change.profilesGained]))
        }
        add(try encoder.encode(removedLists))
        add(try encoder.encode(newProfiles))
        for names in [newlyBlocked, newlyUnblocked] { add(PolicyFileList.text(names)) }
        return hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// `current` with the change made, to ask it questions. The service makes the same change from the operations it is sent.
    public func applied(to current: Configuration) -> Configuration {
        var result = current
        let replaced = Set(lists.map(\.group.id) + removedLists.map(\.id))
        let switchedOff = Set(current.policy.rules.filter { $0.enabled == false }.map(\.id))
        result.profiles += newProfiles
        result.policy.groups = (current.policy.groups ?? []).filter { !replaced.contains($0.id) } + lists.map(\.group)
        result.policy.rules.removeAll { $0.groupID.map(replaced.contains) == true }
        for change in lists {
            result.policy.rules += BlocklistParser.rules(for: change.list.names, groupID: change.group.id).map { rule in
                var rule = rule
                if switchedOff.contains(rule.id) { rule.enabled = false }
                return rule
            }
        }
        return result
    }
}

/// The profiles a policy file names, as the configuration knows them: by ID, or by a name that reads the same as an ID.
private struct ProfileNames {
    let ids: [String: String]
    let new: [Profile]

    init(_ file: PolicyFile, _ current: Configuration) throws {
        var ids: [String: String] = [:]
        var new: [Profile] = []
        for key in file.profiles.keys.sorted() {
            let named = current.profiles.filter { PolicyFile.id(from: $0.name) == key }
            if let exact = current.profiles.first(where: { $0.id == key }) ?? (named.count == 1 ? named[0] : nil) {
                guard !ids.values.contains(exact.id) else { throw PolicyFileError(["profiles: '\(key)' is a second name for profile \(exact.name)"]) }
                ids[key] = exact.id
            } else if named.isEmpty {
                ids[key] = key
                new.append(Profile(id: key, name: key, mode: current.policy.mode ?? .interactive))
            } else {
                throw PolicyFileError(["profiles: \(named.count) profiles are called '\(key)'"])
            }
        }
        self.ids = ids
        self.new = new
    }
}

/// The names a set of blocklists blocks, each with all below it. Entries and lists that are switched off do not count.
struct NameCoverage {
    /// Every name of every blocklist, by group, switched off or not.
    private(set) var names: [String: [String]] = [:]
    /// The names switched off in each group: in the group's own list or as an entry.
    private(set) var disabled: [String: Set<String>]
    private var active: Set<String> = []
    private var hosts: Set<String> = []

    init(_ policy: Policy, groups: [RuleGroup]) {
        let lists = Dictionary(groups.filter(\.isBlocklist).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        disabled = lists.mapValues { Set($0.disabledDomains ?? []) }
        for rule in policy.rules {
            guard let id = rule.groupID, let list = lists[id], let destination = rule.destination, let name = destination.value else { continue }
            if destination.kind == .domain {
                names[id, default: []].append(name)
                if rule.enabled == false { disabled[id, default: []].insert(name) }
                if list.enabled, disabled[id]?.contains(name) != true { active.insert(name) }
            } else if destination.kind == .host, list.enabled, rule.enabled != false {
                hosts.insert(name)
            }
        }
    }
    mutating func add(_ listed: [String], of group: RuleGroup, except off: Set<String>) {
        guard group.enabled else { return }
        active.formUnion(Set(listed).subtracting(off))
    }
    func covers(_ name: String) -> Bool { hosts.contains(name) || BlocklistParser.covers(active, name) }
}
