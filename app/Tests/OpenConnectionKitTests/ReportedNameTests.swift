import Foundation
import Testing

@testable import OpenConnectionKit

/// A name only the program gave stands beside the address it was given for, never in its place.
struct ReportedNameTests {
    private func connection(_ id: String, claims: String?) -> MonitorConnection {
        var made = MonitorConnection(
            id: id, processPath: "/usr/bin/nc", remoteAddress: "192.0.2.7", remotePort: 443, firstSeen: Date(timeIntervalSince1970: 1_800_000_000))
        made.assertedHostname = claims
        return made
    }

    @Test("an address says what every program called it, and nothing when they differ")
    func besideTheAddress() throws {
        let one = [connection("a", claims: "example.com"), connection("b", claims: "example.com")]
        let row = try #require(MonitorAggregator.rows(one, hierarchy: .host).first)
        #expect(row.title == "192.0.2.7" && row.reported == "example.com")
        let two = [connection("a", claims: "example.com"), connection("b", claims: "other.example")]
        #expect(MonitorAggregator.rows(two, hierarchy: .host).first?.reported == nil)
    }
}
