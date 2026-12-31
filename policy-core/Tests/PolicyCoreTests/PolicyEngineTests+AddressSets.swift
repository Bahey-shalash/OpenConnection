import Foundation
import Testing
@testable import PolicyCore

/// Spec row 15: the Bonjour, multicast, broadcast and local network address sets.
extension PolicyEngineTests {
    @Test("bonjour is an address set and not local names")
    func bonjourIsAnAddressSetAndNotLocalNames() throws {
        var e = try makeEngine([Rule(id: "bonjour", action: .allow, destination: Destination(.bonjour))])
        for address in ["169.254.10.20", "fe80::1", "febf::1"] { #expect(e.evaluate(rowFlow(address, names: nil)).ruleID == "bonjour", "\(address)") }
        for address in ["169.255.0.1", "fec0::1", "10.0.0.2", "224.0.0.251"] { #expect(e.evaluate(rowFlow(address, names: nil)).action == .ask, "\(address)") }
        #expect(e.evaluate(rowFlow("203.0.113.9", names: ["printer.local"])).action == .ask, "a .local name no longer matches")
    }
    @Test("multicast, broadcast and local network are address sets")
    func multicastBroadcastAndLocalNetworkAreAddressSets() throws {
        var e = try makeEngine([Rule(id: "multi", action: .allow, destination: Destination(.multicast))])
        for address in ["224.0.0.1", "239.255.255.255", "ff02::fb", "ff00::1"] {
            #expect(e.evaluate(rowFlow(address, names: nil)).ruleID == "multi", "\(address)")
        }
        #expect(e.evaluate(rowFlow("240.0.0.1", names: nil)).action == .ask)
        e = try makeEngine([Rule(id: "local", action: .allow, destination: Destination(.localNetwork))], local: ["100.64.0.0/16", "198.51.100.1-198.51.100.9"])
        for address in [
            "224.0.0.251", "ff01::1", "ff02::1", "ff03::1", "ff05::2", "10.2.0.1", "172.16.0.1", "172.31.255.1", "192.168.7.5", "fd12:3456::1", "169.254.3.3",
            "fe80::9", "100.64.9.9", "198.51.100.5"
        ] {
            #expect(e.evaluate(rowFlow(address, names: nil)).ruleID == "local", "\(address)")
        }
        for address in [
            "224.0.1.1", "ff04::1", "172.32.0.1", "172.15.0.1", "192.169.0.1", "11.0.0.1", "fc00::1", "8.8.8.8", "100.65.0.1", "198.51.100.10", "2001:db8::1"
        ] {
            #expect(e.evaluate(rowFlow(address, names: nil)).action == .ask, "\(address)")
        }
        // Rows 15 and 25: the adapter flag and interface subnets are not the source of truth.
        var adapter = rowFlow("203.0.113.77", names: nil)
        adapter.isLocalNetwork = true
        #expect(e.evaluate(adapter).action == .ask)
        var legacy = PolicyEngine.Options()
        legacy.adapterLocalNetworkFlagCounts = true
        e = try makeEngine([Rule(id: "local", action: .allow, destination: Destination(.localNetwork))], options: legacy)
        #expect(e.evaluate(adapter).ruleID == "local")
        e = try makeEngine([Rule(id: "bc", action: .allow, destination: Destination(.broadcast))], broadcast: ["192.0.2.255"])
        #expect(e.evaluate(rowFlow("255.255.255.255", names: nil)).ruleID == "bc")
        #expect(e.evaluate(rowFlow("127.255.255.255", names: nil)).ruleID == "bc")
        #expect(e.evaluate(rowFlow("192.0.2.255", names: nil)).ruleID == "bc")
        #expect(e.evaluate(rowFlow("192.0.2.254", names: nil)).action == .ask)
        #expect(throws: (any Error).self) { try makeEngine([], local: ["not-an-address"]) }
    }

    // MARK: Rows 1, 2 and 20

    /// macOS writes the number of the interface into the address it reads from such a text, so the rule fitted no connection at all.
    @Test("a rule for a link-local address written with its interface blocks that address", arguments: ["fe80::1%lo0", "fe80::1%gone9"])
    func aRuleForALinkLocalAddressWithItsInterfaceBlocksIt(value: String) throws {
        var engine = try PolicyEngine(policy: Policy(rules: [Rule(id: "deny", action: .deny, destination: Destination(.ip, value))]))
        #expect(engine.evaluate(flow("fe80::1")).ruleID == "deny")
        #expect(engine.evaluate(flow("fe80::2")).ruleID == nil)
        #expect(try IPAddressSet(["fe80::1%lo0-fe80::5%lo0"]).contains("fe80::3"))
    }
}
