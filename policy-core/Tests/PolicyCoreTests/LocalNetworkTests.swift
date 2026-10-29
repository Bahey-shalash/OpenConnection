import Foundation
import XCTest
@testable import PolicyCore

/// `LocalNetwork` (SRP-MDL-05, BUG-MDL-06): the one classifier behind the engine's "Local Network" destination, the map labels and the
/// monitor's "include local network" switch. The engine and the classifier must agree on every address.
final class LocalNetworkTests: XCTestCase {
    private static let builtIn = [
        "10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.1.5", "169.254.9.9", "224.0.0.251", "fe80::1", "fd12:3456::1", "ff02::fb", "::ffff:10.0.0.1"
    ]
    private static let outside = ["8.8.8.8", "172.32.0.1", "172.15.0.1", "192.169.0.1", "2001:db8::1", "ff0e::1", "224.0.1.1", "not an address", ""]

    private func engineSays(_ address: String, additional: [String]) throws -> Bool {
        let rule = Rule(id: "lan", action: .allow, destination: Destination(.localNetwork))
        var engine = try PolicyEngine(policy: Policy(rules: [rule], localNetworkAddresses: additional.isEmpty ? nil : additional))
        let flow = Flow(
            id: "f", process: ProcessIdentity(path: "/"), userID: 0, direction: .outgoing, transport: .tcp, remoteAddress: address, timestamp: .distantPast)
        return engine.evaluate(flow).ruleID == "lan"
    }

    func testTheBuiltInSetIsWhatALocalNetworkRuleMatches() throws {
        for address in Self.builtIn + Self.outside + ["127.0.0.1", "::1", "255.255.255.255"] {
            XCTAssertEqual(LocalNetwork.builtIn.contains(address), try engineSays(address, additional: []), address)
        }
        for address in Self.builtIn { XCTAssertTrue(LocalNetwork.builtIn.contains(address), address) }
        for address in Self.outside { XCTAssertFalse(LocalNetwork.builtIn.contains(address), address) }
    }

    func testAdditionalRangesAreAddedAndAgreeWithTheEngine() throws {
        let ranges = ["203.0.113.0/24", "198.51.100.7", "100.64.0.1 - 100.64.0.9", "2001:db8::/32"]
        let network = LocalNetwork(additionalRanges: ranges)
        for address in ["203.0.113.77", "198.51.100.7", "100.64.0.5", "2001:db8::beef", "10.0.0.1", "8.8.8.8", "198.51.100.8", "100.64.0.10"] {
            XCTAssertEqual(network.contains(address), try engineSays(address, additional: ranges), address)
        }
        XCTAssertTrue(network.contains("203.0.113.77"))
        XCTAssertFalse(LocalNetwork.builtIn.contains("203.0.113.77"))
    }

    func testAnInvalidAdditionalEntryIsLeftOutAndTheRestStay() {
        let network = LocalNetwork(additionalRanges: ["bogus", "10.0.0.0/33", "203.0.113.0/24"])
        XCTAssertTrue(network.contains("203.0.113.1"))
        XCTAssertFalse(network.contains("198.51.100.1"))
        XCTAssertFalse(LocalNetwork(additionalRanges: ["bogus"]).contains("198.51.100.1"))
    }

    /// BUG-MDL-06: the monitor's "local" is the engine's set plus this machine, broadcast and the user's ranges, not four address prefixes.
    func testLocalTrafficAddsThisMachineAndBroadcastToTheEnginesSet() {
        let network = LocalNetwork(additionalRanges: ["203.0.113.0/24"])
        for address in Self.builtIn + ["127.0.0.1", "127.8.9.10", "::1", "255.255.255.255", "203.0.113.4", "::ffff:127.0.0.1"] {
            XCTAssertTrue(network.isLocalTraffic(address), address)
        }
        for address in Self.outside + ["198.51.100.1", "::2"] { XCTAssertFalse(network.isLocalTraffic(address), address) }
        XCTAssertFalse(network.contains("127.0.0.1"), "loopback is not in the Local Network set a rule matches")
    }

    func testRangeSyntaxIsWhatTheEngineAccepts() {
        for valid in ["10.0.0.0/8", "192.168.1.5", "fd00::/8", "::1", " 10.0.0.0/8 ", "10.0.0.1-10.0.0.9", "::ffff:10.0.0.0/104"] {
            XCTAssertTrue(LocalNetwork.isValidRange(valid), valid)
            XCTAssertNotNil(try? PolicyEngine(policy: Policy(rules: [], localNetworkAddresses: [valid])), valid)
        }
        for invalid in ["", "10.0.0.0/33", "abc", "10.0.0/8", "fd00::/129", "1.2.3.4/x", "1.2.3.4/", "10.0.0.9-10.0.0.1", "1.2.3.4-::1"] {
            XCTAssertFalse(LocalNetwork.isValidRange(invalid), invalid)
            XCTAssertNil(try? PolicyEngine(policy: Policy(rules: [], localNetworkAddresses: [invalid])), invalid)
        }
    }

    func testIPAddressSyntax() {
        for valid in ["1.2.3.4", "::1", "2001:db8::1", "::ffff:1.2.3.4"] { XCTAssertTrue(IPAddressSyntax.isValid(valid), valid) }
        for invalid in ["", "1.2.3", "1.2.3.4/8", "example.com", "1.2.3.4 ", "256.1.1.1"] { XCTAssertFalse(IPAddressSyntax.isValid(invalid), invalid) }
    }
}
