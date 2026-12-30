import Foundation
import Testing

@testable import DaemonHost

/// The note macOS keeps beside the router it checked, which stands in for the neighbour table.
struct SystemRouterIdentityTests {
    private func service(_ router: String, _ hardware: String?, on interface: String = "en0") -> [String: Any] {
        var service: [String: Any] = ["Router": router, "ARPResolvedIPAddress": router, "InterfaceName": interface]
        service["ARPResolvedHardwareAddress"] = hardware
        return service
    }
    private func read(_ services: [String: Any], on interface: String? = "en0") -> String? {
        SystemRouterIdentity.confirmedRouter("192.168.1.1", onInterface: interface, in: services)?.text
    }

    @Test("the note counts for its router and its interface only")
    func theNoteCountsForItsRouterAndInterface() {
        let services: [String: Any] = [
            "a": service("192.168.1.1", "10:00:00:00:00:01"), "b": service("192.168.1.1", "10:00:00:00:00:02", on: "en7"),
            "c": service("10.0.0.1", "10:00:00:00:00:03")
        ]
        #expect(read(services) == "10:00:00:00:00:01")
        #expect(read(services, on: "en7") == "10:00:00:00:00:02")
        #expect(read(services, on: "en9") == nil)
        #expect(read(services, on: nil) == nil, "two services disagree")
        #expect(read(["a": service("192.168.1.1", nil)]) == nil)
        #expect(read(["a": service("192.168.1.1", "nonsense"), "b": "text"]) == nil)
        #expect(read([:]) == nil)
    }
}
