/// Damaged files the service found at its start. The last change to each may be missing.
public struct StorageRepairs: Codable, Equatable, Sendable {
    /// The rules, groups and profiles are the version before the last one.
    public var rules: Bool
    /// The settings are the version before the last one.
    public var settings: Bool
    /// Blocklist groups that are empty until their list is updated or imported again.
    public var emptiedLists: [String]
    public init(rules: Bool, settings: Bool, emptiedLists: [String]) {
        self.rules = rules
        self.settings = settings
        self.emptiedLists = emptiedLists
    }
}
