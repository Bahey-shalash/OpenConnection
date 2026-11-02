import Testing

@testable import TrafficStats

/// The history of two users that the erase suites fill, and the check that nothing named is left of it.
enum EraseHistoryFakes {
    static let t0: Int64 = 1_800_000_000

    static var configuration: HistoryConfiguration {
        var configuration = HistoryConfiguration.allTime
        configuration.maxDestinations = 100
        return configuration
    }

    /// Two users with traffic, a hidden connection, a destination and two rules in use.
    static var events: [TrafficEvent] {
        [
            .open(
                at: t0, connectionID: "c1", codeIdentity: "/usr/bin/secret-tool", host: "tracker.example", remoteAddress: "203.0.113.5", remotePort: 443,
                ruleID: "r1", outcome: .allowed),
            .data(at: t0 + 1, connectionID: "c1", bytesIn: 1_000, bytesOut: 10),
            .open(at: t0 + 2, connectionID: "c2", codeIdentity: "/usr/bin/secret-tool", host: "other.example", ruleID: "r2", outcome: .denied, userID: 7),
            .open(at: t0 + 3, connectionID: "c3", codeIdentity: "/usr/bin/hidden-tool", host: "hidden.example", outcome: .allowed),
            .nameless(.data, at: t0 + 4, bytesIn: 5, bytesOut: 5)
        ]
    }

    static func filled() throws -> TrafficHistory {
        var h = try TrafficHistory(configuration: configuration, salt: Array(repeating: 9, count: 16))
        for e in events { #expect(h.apply(.event(e)) == nil) }
        #expect(h.hide(connectionIDs: ["c3"], userID: 0) == 1)
        #expect(h.recordRuleMatch(ruleID: "r1", at: t0 + 5) == nil)
        return h
    }

    static func expectNothingNamedIsLeft(_ h: TrafficHistory, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(h.connectionCount == 0, sourceLocation: sourceLocation)
        #expect(h.hiddenCount == 0, "the digests of hidden connections are identities too", sourceLocation: sourceLocation)
        #expect(h.destinationCount == 0, sourceLocation: sourceLocation)
        #expect(h.counters(.all) == Counters(), sourceLocation: sourceLocation)
        #expect(h.counters(.hidden) == Counters(), sourceLocation: sourceLocation)
        #expect(h.top(.process, windowSeconds: nil).isEmpty, sourceLocation: sourceLocation)
        #expect(h.top(.host, windowSeconds: 1_000_000_000).isEmpty, sourceLocation: sourceLocation)
        #expect(h.bucketCountsPerTier == Array(repeating: 0, count: h.configuration.tiers.count), sourceLocation: sourceLocation)
        #expect(h.destinations(scope: .all).isEmpty, sourceLocation: sourceLocation)
        let bytes = String(decoding: h.encodeSnapshot(), as: UTF8.self)
        for word in ["secret-tool", "tracker.example", "other.example", "hidden-tool", "203.0.113.5"] {
            #expect(!bytes.contains(word), "\(word) is still in the serialized state", sourceLocation: sourceLocation)
        }
    }
}
