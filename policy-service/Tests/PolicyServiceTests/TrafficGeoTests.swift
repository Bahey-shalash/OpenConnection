import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// The local-network classification the geo summary relies on.
struct TrafficGeoTests {
    /// BUG-SVC-04: the "Local Network" label follows the engine's built-in local-network set, so a "Local Network" rule matches every
    /// address the map labels local and none it does not.
    @Test("addresses are classified as local or not")
    func localAddressClassification() throws {
        let local = [
            "10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.0.1", "169.254.1.1", "224.0.0.251", "fe80::1", "fd12:3456::1", "ff01::1",
            "ff02::fb", "ff03::1", "ff05::2", "::ffff:192.168.1.1", "::ffff:10.0.0.1"
        ]
        // Shared address space (Tailscale), loopback, "this network", broadcast, wider multicast and fc00::/8 are not local to the engine.
        let remote = [
            "8.8.8.8", "172.15.0.1", "172.32.0.1", "100.64.0.1", "100.127.255.255", "100.63.255.255", "100.128.0.1", "192.169.0.1", "198.51.100.1",
            "127.0.0.1", "0.0.0.0", "255.255.255.255", "224.0.1.1", "239.255.255.250", "::1", "::", "fc00::1", "ff0e::1", "2001:db8::1",
            "2606:4700::1111", "::ffff:8.8.8.8", "fe00::1", "not an address", ""
        ]
        for address in local { #expect(LocalAddress.isLocal(address), "\(address)") }
        for address in remote { #expect(!(LocalAddress.isLocal(address)), "\(address)") }
        // The same answer as a "Local Network" rule in the engine.
        var engine = try PolicyEngine(policy: Policy(rules: [Rule(id: "lan", action: .deny, destination: Destination(.localNetwork))]))
        for address in local + remote {
            let flow = Flow(
                id: address, process: ProcessIdentity(path: "/usr/bin/curl"), userID: 501, direction: .outgoing, transport: .udp, remoteAddress: address,
                timestamp: Date(timeIntervalSince1970: 1_800_000_000))
            #expect((engine.evaluate(flow).ruleID == "lan") == LocalAddress.isLocal(address), "\(address)")
        }
    }

    /// The bytes are what the filter counted. Past the largest number the sum stays there; it used to stop the service.
    @Test("a place whose bytes pass the largest number keeps it")
    func placeSumsSaturate() {
        let place = TrafficLocation(kind: .located, countryCode: "CH")
        let pair = TrafficDestinationRow(
            process: "/usr/bin/curl", host: "a.example", firstSeen: 1, lastSeen: 2, connections: .max, allowed: .max, denied: .max, bytesIn: .max,
            bytesOut: .max,
            location: place)
        var builder = GeoSummaryBuilder(groupBy: .country, databaseAvailable: true)
        builder.add([pair, pair])
        var other = pair
        (other.location, other.bytesIn) = (TrafficLocation(kind: .located, countryCode: "JP"), 1)
        builder.add([other])
        let summary = builder.summary(windowSeconds: 60, limit: 10, truncated: false, geo: nil)
        #expect(summary.groups.map(\.key) == ["CH", "JP"])
        #expect(summary.groups.first?.bytesIn == .max)
        #expect(summary.groups.first?.connections == .max)
        #expect(summary.totalConnections == .max)
    }
}
