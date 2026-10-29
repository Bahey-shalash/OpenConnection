import GroupMembershipPort

/// Group membership from a table, so a test decides who is in `admin` instead of depending on the machine's accounts.
public struct FixedGroupMembership: GroupMembership {
    public let members: [String: Set<UInt32>]
    /// `members` maps a group name to its user IDs. A group that is not in the table does not exist (nil).
    public init(_ members: [String: Set<UInt32>]) { self.members = members }
    /// The `admin` group with these members.
    public static func admins(_ userIDs: Set<UInt32>) -> FixedGroupMembership { FixedGroupMembership(["admin": userIDs]) }
    public func isMember(userID: UInt32, ofGroup name: String) -> Bool? { members[name].map { $0.contains(userID) } }
}
