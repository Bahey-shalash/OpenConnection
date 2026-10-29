import Darwin
import Darwin.membership

/// Whether a user belongs to a local group, as the system's directory service answers it (nested groups included). The service
/// asks it who may change the configuration when the daemon settings list no writers (owner decision 2: the `admin` group).
public protocol GroupMembership: Sendable {
    /// nil when the group or the user cannot be resolved. A caller treats nil as "not a member".
    func isMember(userID: UInt32, ofGroup name: String) -> Bool?
}

/// The live adapter: `getgrnam_r` for the group, then `mbr_check_membership` on the two directory UUIDs, so a member through a
/// nested group or a directory account counts like one listed in `/etc/group`.
public struct DirectoryGroupMembership: GroupMembership {
    public init() {}
    public func isMember(userID: UInt32, ofGroup name: String) -> Bool? {
        guard let groupID = Self.groupID(named: name) else { return nil }
        var user = uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var group = user
        guard mbr_uid_to_uuid(userID, &user) == 0, mbr_gid_to_uuid(groupID, &group) == 0 else { return nil }
        var member: Int32 = 0
        guard mbr_check_membership(&user, &group, &member) == 0 else { return nil }
        return member != 0
    }
    private static func groupID(named name: String) -> gid_t? {
        var entry = group()
        var found: UnsafeMutablePointer<group>?
        var buffer = [CChar](repeating: 0, count: 16_384)
        guard getgrnam_r(name, &entry, &buffer, buffer.count, &found) == 0, found != nil else { return nil }
        return entry.gr_gid
    }
}
