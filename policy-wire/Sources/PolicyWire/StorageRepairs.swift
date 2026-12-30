/// What the service had to make good at its start: damaged files, or what it did after it had ended early several times. The last change to each
/// file named here may be missing.
public struct StorageRepairs: Codable, Equatable, Sendable {
    /// The rules, groups and profiles are the version before the last one.
    public var rules: Bool
    /// The settings are the version before the last one.
    public var settings: Bool
    /// Blocklist groups that are empty until their list is updated or imported again.
    public var emptiedLists: [String]
    /// The service had crashed several times in a row, so it took back the last change to `rules` and `settings` on purpose. Those files were not
    /// damaged. nil otherwise, as from a service of an earlier version.
    public var afterCrashes: Bool?
    /// Blocklist groups left out after more crashes, until the service starts again or their list is updated. Their rules are still on the disk.
    public var pausedLists: [String]?
    /// The service's own settings file (who may talk to it, where its files are) is the version it last ran well with.
    public var serviceFile: Bool?

    public static let none = StorageRepairs(rules: false, settings: false, emptiedLists: [])

    public init(
        rules: Bool, settings: Bool, emptiedLists: [String], afterCrashes: Bool? = nil, pausedLists: [String]? = nil, serviceFile: Bool? = nil
    ) {
        self.rules = rules
        self.settings = settings
        self.emptiedLists = emptiedLists
        self.afterCrashes = afterCrashes
        self.pausedLists = pausedLists
        self.serviceFile = serviceFile
    }

    /// With what was found damaged or left out while the files were read. nil when there is nothing to tell.
    public func adding(rules: Bool, settings: Bool, emptiedLists: [String], pausedLists: [String]) -> StorageRepairs? {
        let all = StorageRepairs(
            rules: self.rules || rules, settings: self.settings || settings, emptiedLists: emptiedLists, afterCrashes: afterCrashes,
            pausedLists: pausedLists.isEmpty ? nil : pausedLists, serviceFile: serviceFile)
        return all.isEmpty ? nil : all
    }

    /// What is left to tell once the groups in `filled` hold rules again, because those block as before. nil when that is nothing.
    public func leavingOut(_ filled: Set<String>) -> StorageRepairs? {
        var open = self
        open.emptiedLists.removeAll(where: filled.contains)
        open.pausedLists?.removeAll(where: filled.contains)
        return open.isEmpty ? nil : open
    }

    /// Nothing is missing or out of force, so there is nothing to tell.
    public var isEmpty: Bool { !rules && !settings && emptiedLists.isEmpty && (pausedLists ?? []).isEmpty && serviceFile != true }
}
