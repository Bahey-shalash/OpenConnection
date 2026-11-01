import GroupMembershipPort
import PortsTestSupport
import Testing

struct FixedGroupMembershipTests {
    @Test("the fixed group membership meets the group membership contract")
    func meetsTheGroupMembershipContract() {
        #expect(throws: Never.self) { try GroupMembershipContract.verify(FixedGroupMembership.admins([0])) }
    }
}
