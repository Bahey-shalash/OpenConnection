import PolicyCore
import Testing

@Suite struct SystemAccountsTests {
    @Test(arguments: [(UInt32(0), true), (65, true), (499, true), (UInt32(bitPattern: -2), true), (500, false), (501, false), (1_000, false)])
    func macOSServicesAreToldFromPeople(userID: UInt32, isSystem: Bool) {
        #expect(SystemAccounts.contains(userID) == isSystem)
    }
}
