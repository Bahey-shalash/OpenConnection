import Testing

@testable import OpenConnectionKit

/// What the engine accepts for an additional local range, including an inclusive range of addresses (`LocalNetwork.isValidRange`).
extension AppSettingsTests {
    @Test("an address range the engine accepts is valid", arguments: ["10.0.0.0/8", "192.168.1.5", "fd00::/8", "::1", "10.0.0.1 - 10.0.0.9"])
    func addressRangeTheEngineAcceptsIsValid(range: String) {
        #expect(AppSettings.validRange(range), "\(range)")
    }

    @Test(
        "an address range the engine refuses is invalid",
        arguments: ["", "10.0.0.0/33", "abc", "10.0.0/8", "fd00::/129", "1.2.3.4/x", "1.2.3.4/", "10.0.0.9-10.0.0.1"])
    func addressRangeTheEngineRefusesIsInvalid(range: String) {
        #expect(!AppSettings.validRange(range), "\(range)")
    }
}
