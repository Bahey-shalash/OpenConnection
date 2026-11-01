import GroupMembershipPort
import PortsTestSupport
import SharedTestSupport
import Testing

/// Asks the machine's directory service about root, `nobody` and an unknown group.
@Suite(.tags(.integration))
struct DirectoryGroupMembershipIntegrationTests {
    @Test("the directory group membership meets the group membership contract")
    func meetsTheGroupMembershipContract() {
        #expect(throws: Never.self) { try GroupMembershipContract.verify(DirectoryGroupMembership()) }
    }
}
