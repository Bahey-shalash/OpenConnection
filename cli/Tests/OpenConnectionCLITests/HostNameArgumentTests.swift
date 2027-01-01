import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionCLI

/// A mistyped address is not a host name: a rule for it would match nothing, and whoever wrote it would think the address blocked.
struct HostNameArgumentTests {
    @Test("no rule is made for a mistyped address", arguments: ["999.1.1.1", "1.2.3", "1.2.3.4.", "10.0.0.256", "0x7f.0x1"])
    func aMistypedAddressIsRefused(_ text: String) async {
        for command in [["rule", "add", "deny"], ["propose-rule", "deny"], ["explain"]] {
            let service = FakeService()
            let run = await invoke(command + [text], service: service)
            #expect(run.status == 2, "\(command): \(run.out)\(run.err)")
            #expect(service.configuration.policy.rules.isEmpty)
        }
    }

    @Test("a name that has numbers in it is still a host name", arguments: ["1.example.com", "example1", "10.in-addr.arpa", "x.123abc"])
    func aNameWithNumbersIsAccepted(_ text: String) async {
        let service = FakeService()
        let run = await invoke(["rule", "add", "deny", text], service: service)
        #expect(run.status == 0, "\(run.err)")
        #expect(service.configuration.policy.rules.first?.destination?.value == text)
    }
}
