import Foundation
import Testing
@testable import PolicyCore

/// `LocalNetwork` (SRP-MDL-05, BUG-MDL-06): the one classifier behind the engine's "Local Network" destination, the map labels and the
/// monitor's "include local network" switch. The engine and the classifier must agree on every address.
struct LocalNetworkTests {
    static let builtIn = [
        "10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.1.5", "169.254.9.9", "224.0.0.251", "fe80::1", "fd12:3456::1", "ff02::fb", "::ffff:10.0.0.1"
    ]
    static let outside = ["8.8.8.8", "172.32.0.1", "172.15.0.1", "192.169.0.1", "2001:db8::1", "ff0e::1", "224.0.1.1", "not an address", ""]

    private func engineSays(_ address: String, additional: [String]) throws -> Bool {
        let rule = Rule(id: "lan", action: .allow, destination: Destination(.localNetwork))
        var engine = try PolicyEngine(policy: Policy(rules: [rule], localNetworkAddresses: additional.isEmpty ? nil : additional))
        let flow = Flow(
            id: "f", process: ProcessIdentity(path: "/"), userID: 0, direction: .outgoing, transport: .tcp, remoteAddress: address, timestamp: .distantPast)
        return engine.evaluate(flow).ruleID == "lan"
    }

    @Test(
        "the built-in set is what a local network rule matches",
        arguments: LocalNetworkTests.builtIn + LocalNetworkTests.outside + ["127.0.0.1", "::1", "255.255.255.255"])
    func builtInSetIsWhatALocalNetworkRuleMatches(address: String) throws {
        #expect(LocalNetwork.builtIn.contains(address) == (try engineSays(address, additional: [])))
    }

    @Test("a built-in address is local", arguments: LocalNetworkTests.builtIn)
    func builtInAddressIsLocal(address: String) {
        #expect(LocalNetwork.builtIn.contains(address))
    }

    @Test("an address outside the built-in set is not local", arguments: LocalNetworkTests.outside)
    func addressOutsideTheBuiltInSetIsNotLocal(address: String) {
        #expect(!LocalNetwork.builtIn.contains(address))
    }

    @Test(
        "additional ranges are added and agree with the engine",
        arguments: ["203.0.113.77", "198.51.100.7", "100.64.0.5", "2001:db8::beef", "10.0.0.1", "8.8.8.8", "198.51.100.8", "100.64.0.10"])
    func additionalRangesAreAddedAndAgreeWithTheEngine(address: String) throws {
        let ranges = ["203.0.113.0/24", "198.51.100.7", "100.64.0.1 - 100.64.0.9", "2001:db8::/32"]
        let network = LocalNetwork(additionalRanges: ranges)
        #expect(network.contains(address) == (try engineSays(address, additional: ranges)))
    }

    @Test("an additional range is not part of the built-in set")
    func additionalRangeIsNotPartOfTheBuiltInSet() {
        let network = LocalNetwork(additionalRanges: ["203.0.113.0/24", "198.51.100.7", "100.64.0.1 - 100.64.0.9", "2001:db8::/32"])
        #expect(network.contains("203.0.113.77"))
        #expect(!LocalNetwork.builtIn.contains("203.0.113.77"))
    }

    @Test("an invalid additional entry is left out and the rest stay")
    func invalidAdditionalEntryIsLeftOutAndTheRestStay() {
        let network = LocalNetwork(additionalRanges: ["bogus", "10.0.0.0/33", "203.0.113.0/24"])
        #expect(network.contains("203.0.113.1"))
        #expect(!network.contains("198.51.100.1"))
        #expect(!LocalNetwork(additionalRanges: ["bogus"]).contains("198.51.100.1"))
    }

    /// BUG-MDL-06: the monitor's "local" is the engine's set plus this machine, broadcast and the user's ranges, not four address prefixes.
    @Test(
        "local traffic adds this machine, broadcast and the user's ranges to the engine's set",
        arguments: LocalNetworkTests.builtIn + ["127.0.0.1", "127.8.9.10", "::1", "255.255.255.255", "203.0.113.4", "::ffff:127.0.0.1"])
    func localTrafficAddsThisMachineBroadcastAndTheUsersRangesToTheEnginesSet(address: String) {
        #expect(LocalNetwork(additionalRanges: ["203.0.113.0/24"]).isLocalTraffic(address))
    }

    @Test("an outside address is not local traffic", arguments: LocalNetworkTests.outside + ["198.51.100.1", "::2"])
    func outsideAddressIsNotLocalTraffic(address: String) {
        #expect(!LocalNetwork(additionalRanges: ["203.0.113.0/24"]).isLocalTraffic(address))
    }

    @Test("loopback is not in the set a local network rule matches")
    func loopbackIsNotInTheSetALocalNetworkRuleMatches() {
        #expect(!LocalNetwork(additionalRanges: ["203.0.113.0/24"]).contains("127.0.0.1"))
    }

    @Test(
        "a range the engine accepts is valid",
        arguments: ["10.0.0.0/8", "192.168.1.5", "fd00::/8", "::1", " 10.0.0.0/8 ", "10.0.0.1-10.0.0.9", "::ffff:10.0.0.0/104"])
    func rangeTheEngineAcceptsIsValid(range: String) {
        #expect(LocalNetwork.isValidRange(range), "the classifier")
        #expect((try? PolicyEngine(policy: Policy(rules: [], localNetworkAddresses: [range]))) != nil, "the engine")
    }

    @Test(
        "a range the engine refuses is invalid",
        arguments: ["", "10.0.0.0/33", "abc", "10.0.0/8", "fd00::/129", "1.2.3.4/x", "1.2.3.4/", "10.0.0.9-10.0.0.1", "1.2.3.4-::1"])
    func rangeTheEngineRefusesIsInvalid(range: String) {
        #expect(!LocalNetwork.isValidRange(range), "the classifier")
        #expect((try? PolicyEngine(policy: Policy(rules: [], localNetworkAddresses: [range]))) == nil, "the engine")
    }
}
