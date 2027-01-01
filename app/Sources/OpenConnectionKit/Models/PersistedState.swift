import Foundation
import PolicyCore

public struct RuleMetadata: Codable, Equatable, Sendable {
    public var createdAt: Date
    public var modifiedAt: Date
    public var lastUsedAt: Date?
    public var useCount: Int = 0
    public var approved: Bool = true
    public init(createdAt: Date, approved: Bool = true) {
        self.createdAt = createdAt
        modifiedAt = createdAt
        self.approved = approved
    }
}

public enum GroupKind: String, Codable, Sendable { case local, subscribed, imported, builtIn }
public struct GroupMetadata: Codable, Equatable, Sendable {
    public var name: String
    public var details: String = ""
    public var kind: GroupKind = .local
    public var subscriptionURL: String?
    public var lastChecked: Date?
    public var lastChanged: Date?
    public var lastError: String?
    public var disableNewAllowRules = false
    /// For `kind == .builtIn`: the shipped list this group was installed from (`BuiltInBlocklists.catalogue` id, file name stem).
    public var builtInID: String?
    /// For a shipped list: the names its file held when the list was last read from it. A newer file then changes only what the app changed.
    public var shippedNames: [String]?
    /// Names its file held once and no longer does. A backup from before that brings them back, and they are not the person's own.
    public var droppedNames: [String]?
    /// The build of the app that wrote `shippedNames`. An older one leaves the list as a newer one made it.
    public var shippedBuild: Int?
    public init(name: String, details: String = "", kind: GroupKind = .local, subscriptionURL: String? = nil) {
        self.name = name
        self.details = details
        self.kind = kind
        self.subscriptionURL = subscriptionURL
    }
}

public enum StoreError: Error, Equatable, CustomStringConvertible, Sendable {
    case locked, notFound, invalid(String)
    public var description: String {
        switch self {
        case .locked: tr("Rule editing is turned off in Security settings.")
        case .notFound: tr("That item no longer exists.")
        case .invalid(let m): m
        }
    }
}

/// Everything the store saves to disk. Dates use ISO 8601.
public struct PersistedState: Codable, Sendable {
    public var configuration: Configuration
    public var ruleMetadata: [String: RuleMetadata]
    public var groupMetadata: [String: GroupMetadata]
    public var activeProfileID: String?
    public var settings: AppSettings
    public init(
        configuration: Configuration, ruleMetadata: [String: RuleMetadata], groupMetadata: [String: GroupMetadata], activeProfileID: String?,
        settings: AppSettings
    ) {
        self.configuration = configuration
        self.ruleMetadata = ruleMetadata
        self.groupMetadata = groupMetadata
        self.activeProfileID = activeProfileID
        self.settings = settings
    }
}
