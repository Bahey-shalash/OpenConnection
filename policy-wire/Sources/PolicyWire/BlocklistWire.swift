import Foundation
import PolicyCore

/// Which blocklists a client wants with their entries. The others come as a number (`ConfigurationSnapshot.omittedRuleCounts`).
public enum BlocklistChoice: Equatable, Sendable {
    case all
    /// Those with at most this many entries.
    case upTo(Int)

    public func takes(_ count: Int) -> Bool {
        switch self {
        case .all: true
        case .upTo(let most): count <= most
        }
    }
}

/// `AgentRPC.blocklistEntries`: the next entries of one list.
public struct BlocklistEntriesRequest: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    public var groupID: String
    /// The revision the client has the other rules of. Another one is refused with `revision-conflict`, and the client starts again.
    public var revision: UInt64
    /// How many entries the client has.
    public var start: Int
    public init(groupID: String, revision: UInt64, start: Int) {
        self.groupID = groupID
        self.revision = revision
        self.start = start
    }
}

/// A part of a list, written in the compact form (`RuleList.compactForm`).
public struct BlocklistEntriesPage: Codable, Sendable {
    /// The most entries of one page, and the size it is kept under. A page has at least one entry.
    public static let maximumEntries = 100_000, maximumBytes = 4 * 1024 * 1024

    /// The entries with their places among all rules (`RuleList.weaving`). Empty at the end of the list.
    public var runs: [RuleRun]
    public init(runs: [RuleRun]) { self.runs = runs }
    public var count: Int { runs.reduce(0) { $0 + $1.rules.count } }
}

extension WireCoding {
    /// Writes long blocklists as text (`RuleList.compactForm`), for a reader that is known to understand it.
    public static var compactEncoder: JSONEncoder {
        let encoder = encoder
        encoder.userInfo[RuleList.compactForm] = true
        return encoder
    }
}

extension ConfigurationChange {
    /// From this many rules on, a replaced configuration is sent in the compact form. Written out in full, it soon is too large to send.
    static let compactFrom = 20_000

    /// The change as it is sent. A service that does not know the compact form refuses the change as a whole.
    public func payload() throws -> Data {
        let isLong = operations.contains { if case .replaceConfiguration(let new) = $0 { new.policy.rules.count >= Self.compactFrom } else { false } }
        return try (isLong ? WireCoding.compactEncoder : WireCoding.encoder).encode(self)
    }
}
