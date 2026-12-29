import PolicyCore
import Testing
@testable import OpenConnectionKit

/// The one vocabulary of the main window (SRP-CFG-08): which destination a launch section name stands for.
struct MainDestinationTests {
    @Test(
        "every launch section name maps to its destination",
        arguments: [
            ("alerts", MainDestination.alerts), ("simulation", .status(.simulation)), ("service", .status(.service)), ("setup", .status(.components)),
            ("subscriptions", .subscriptions()), ("destinations", .destinations), ("blocklists", .blocklists), ("dns", .dns), ("profiles", .profiles),
            ("maintenance", .rules(.maintenance(.noIdentityCheck))), ("unused", .rules(.maintenance(.unused))),
            ("suggestions", .rules(.suggestion(.alertTimeout))),
            ("denied", .rules(.denied)), ("unapproved", .rules(.unapproved)), ("temporary", .rules(.temporary)), ("all", .rules(.all)),
            ("rules", .rules(.all)), ("active", .rules(.active)), ("activity", .activity), ("map", .activity), ("apps", .apps()), ("anything else", .home)
        ])
    func everyLaunchSectionNameMapsToItsDestination(name: String, destination: MainDestination) {
        #expect(MainDestination(launchSection: name) == destination, "\(name)")
    }

    @Test("no launch section name opens Home")
    func noLaunchSectionNameOpensHome() {
        #expect(MainDestination(launchSection: nil) == .home, "nil")
    }
}
