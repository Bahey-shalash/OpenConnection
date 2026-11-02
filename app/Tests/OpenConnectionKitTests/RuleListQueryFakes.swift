import Foundation
import PolicyCore
@testable import OpenConnectionKit

/// Rules and rows for the suites of the Rules list: `RuleListQuery`, `RuleFilter`, `RuleEntry`, `RuleSort`, `RuleRow` and the owner and process kinds.
enum RuleListQueryFakes {
    /// The user ID that the list treats as "me".
    static let me: UInt32 = 501

    static func rule(
        _ id: String, action: Action = .allow, path: String? = nil, user: UInt32? = nil, direction: Direction? = nil, kind: DestinationKind? = nil
    ) -> Rule {
        var r = Rule(id: id, action: action, destination: kind.map { Destination($0, "example.com") })
        r.process = path.map { IdentityPattern(path: $0) }
        r.userID = user
        r.direction = direction
        return r
    }

    static func row(
        _ r: Rule, useCount: Int = 0, modified: Date = Date(timeIntervalSince1970: 0), lastUsed: Date? = nil, approved: Bool = true
    ) -> RuleRow {
        var meta = RuleMetadata(createdAt: Date(timeIntervalSince1970: 0))
        meta.modifiedAt = modified
        meta.useCount = useCount
        meta.lastUsedAt = lastUsed
        meta.approved = approved
        return RuleRow(rule: r, meta: meta, active: true, groupName: nil, profileName: nil, now: Date(timeIntervalSince1970: 0))
    }
}
