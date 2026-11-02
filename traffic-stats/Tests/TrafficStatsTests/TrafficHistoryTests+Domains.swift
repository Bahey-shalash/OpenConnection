import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// How the history groups hosts into domains.
extension TrafficHistoryTests {
    @Test("stats group BBC under its own domain")
    func statsGroupBBCUnderItsOwnDomain() throws {
        var h = try TrafficHistory()
        let traffic: [(String, UInt64)] = [("www.bbc.co.uk", 100), ("static.files.bbc.co.uk", 200), ("www.theguardian.co.uk", 500)]
        for (i, (host, bytes)) in traffic.enumerated() {
            h.apply(.event(.open(at: 1_800_000_000, connectionID: "c\(i)", codeIdentity: "app", host: host, outcome: .allowed)))
            h.apply(.event(.data(at: 1_800_000_000, connectionID: "c\(i)", bytesIn: bytes, bytesOut: 0)))
        }
        #expect(h.topDomains(windowSeconds: nil).map(\.name) == ["theguardian.co.uk", "bbc.co.uk"])
        #expect(h.counters(.domain, name: "bbc.co.uk").bytesIn == 300)
        #expect(h.counters(.domain, name: "bbc.co.uk").connections == 2)
        #expect(h.counters(.domain, name: "co.uk").connections == 0)
        // The adapter's own domain still wins, and the old behaviour remains selectable.
        var legacy = HistoryConfiguration()
        legacy.domainGrouping = .lastTwoLabels
        var l = try TrafficHistory(configuration: legacy)
        l.apply(.event(.open(at: 1_800_000_000, connectionID: "x", codeIdentity: "app", host: "www.bbc.co.uk", outcome: .allowed)))
        #expect(l.counters(.domain, name: "co.uk").connections == 1)
        var explicit = try TrafficHistory()
        explicit.apply(
            .event(.open(at: 1_800_000_000, connectionID: "y", codeIdentity: "app", host: "www.bbc.co.uk", domain: "Custom.Example", outcome: .allowed)))
        #expect(explicit.counters(.domain, name: "custom.example").connections == 1)
    }
}
