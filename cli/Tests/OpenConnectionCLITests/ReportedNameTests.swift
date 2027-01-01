import Foundation
import PolicyWire
import Testing

@testable import OpenConnectionCLI

/// The name a program gave is printed as its claim.
@Suite struct ReportedNameTests {
    @Test("a connection without a name prints what the program called it, marked")
    func printedAsAClaim() {
        var row = TrafficConnectionRow(
            connectionID: "x", process: "/usr/bin/nc", remoteAddress: "192.0.2.7", remotePort: 443, outcome: .allowed, firstSeen: 0, lastSeen: 0,
            bytesIn: 0, bytesOut: 0)
        row.reportedHost = "example.com"
        let zone = TimeZone(identifier: "UTC")!
        for text in [LogCommands.row(row, zone: zone), LogCommands.text(LogCommands.entry(row), zone: zone)] {
            #expect(text.contains("192.0.2.7") && text.contains("says example.com, not confirmed"), "\(text)")
        }
    }
}
