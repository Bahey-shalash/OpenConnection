import Foundation

extension PolicyFile {
    /// A policy file and its lists, made from blocklists in use, with what the file cannot say about them.
    public struct Export: Sendable {
        public var file: PolicyFile
        /// The names of each list, by its path.
        public var names: [String: [String]]
        public var losses: [String]
    }

    /// - Parameter groups: the IDs of the blocklists to write.
    /// - Parameter titles: what people call the lists, by group ID, where that is not in the configuration itself: the files are named after it.
    public static func exporting(_ groups: [String], of configuration: Configuration, titles: [String: String] = [:]) throws -> Export {
        let chosen = (configuration.policy.groups ?? []).filter { $0.isBlocklist && groups.contains($0.id) }
        var profileKeys: [String: String] = [:]
        for profile in configuration.profiles {
            let key = isID(profile.id) ? profile.id : id(from: profile.name)
            guard !profileKeys.values.contains(key) else { throw PolicyFileError(["Two profiles would both be called '\(key)'; rename one"]) }
            profileKeys[profile.id] = key
        }
        var result = Export(file: PolicyFile(mode: .enforce, profiles: [:], lists: [], exceptions: []), names: [:], losses: [])
        for key in profileKeys.values { result.file.profiles[key] = [] }
        let names = NameCoverage(configuration.policy, groups: chosen).names
        var usedExceptions: Set<String> = []
        for group in chosen {
            let title = titles[group.id] ?? group.name ?? group.id
            let listID = freeID(
                PolicyFilePlan.isManaged(group) ? String(group.id.dropFirst(PolicyFilePlan.groupPrefix.count)) : id(from: title),
                taken: Set(result.file.lists.map(\.id)))
            let all = names[group.id] ?? []
            // An imported rule file can hold names that a list file cannot, such as `_dmarc.example.com` or `local`.
            let listed = all.filter(BlocklistParser.reads)
            guard !listed.isEmpty else {
                result.losses.append("\(title): left out, because it has no names" + (all.isEmpty ? "" : " that a list file can hold"))
                continue
            }
            let unread = Set(all).count - Set(listed).count
            if unread > 0 { result.losses.append("\(title): \(unread) \(unread == 1 ? "name" : "names") that a list file cannot hold") }
            let others = configuration.policy.rules.rules(inGroup: group.id).count { $0.destination?.kind != .domain }
            if others > 0 { result.losses.append("\(title): \(others) entries that are not names with all below them") }
            let off = Set(group.disabledDomains ?? []).count
            if off > 0 || !group.enabled { result.losses.append("\(title): what is switched off in it stays only in OpenConnection") }
            let list = List(id: listID, path: listID + ".txt", format: .domains)
            result.file.lists.append(list)
            result.names[list.path] = Array(Set(listed)).sorted()
            for profile in configuration.profiles where !group.isDisabled(inProfile: profile.id) {
                result.file.profiles[profileKeys[profile.id] ?? profile.id, default: []].append(listID)
            }
            for exception in group.exceptions ?? [] {
                guard domain(exception.name) != nil else {
                    result.losses.append("\(title): the exception for \(exception.name)")
                    continue
                }
                add(exception, to: &result.file, list: listID, profiles: profileKeys, used: &usedExceptions)
            }
        }
        return result
    }

    /// Adds `exception` for `list`: to the entry that says the same for another list, or as an entry of its own.
    private static func add(_ exception: ListException, to file: inout PolicyFile, list: String, profiles: [String: String], used: inout Set<String>) {
        let bound = exception.profiles.map { $0.compactMap { profiles[$0] }.sorted() }
        if bound?.isEmpty == true { return }
        var entry = Exception(
            id: isID(exception.id) ? exception.id : id(from: exception.id), domain: exception.name, includesSubdomains: exception.includesSubdomains == true,
            lists: [list], profiles: bound, expiresAt: exception.expiresAt)
        if let same = file.exceptions.firstIndex(where: { other in
            other.id == entry.id && other.domain == entry.domain && other.includesSubdomains == entry.includesSubdomains && other.profiles == entry.profiles
                && other.expiresAt == entry.expiresAt && !other.lists.contains(list)
        }) {
            file.exceptions[same].lists.append(list)
            return
        }
        entry.id = freeID(entry.id, taken: used)
        used.insert(entry.id)
        file.exceptions.append(entry)
    }
    private static func freeID(_ id: String, taken: Set<String>) -> String {
        guard taken.contains(id) else { return id }
        return (2...).lazy.map { "\(id.prefix(42))-\($0)" }.first { !taken.contains($0) } ?? id
    }
}
