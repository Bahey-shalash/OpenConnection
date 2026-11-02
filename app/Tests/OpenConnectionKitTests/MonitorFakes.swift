import Foundation
@testable import OpenConnectionKit

/// Connections for the suites about what the monitor's inspectors and log work out.
enum MonitorFakes {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)

    static func connection(
        _ id: String, process: String = "/usr/bin/curl", host: String? = "a.example.com", address: String = "192.0.2.1", port: UInt16? = 443,
        outcome: MonitorOutcome = .allowed, rule: String? = nil, direction: MonitorConnection.Direction? = .outgoing, at offset: TimeInterval = 0
    ) -> MonitorConnection {
        MonitorConnection(
            id: id, processPath: process, host: host, remoteAddress: address, remotePort: port, outcome: outcome, ruleID: rule, direction: direction,
            firstSeen: t0, lastSeen: t0.addingTimeInterval(offset))
    }

    static func row(level: MonitorLevel = .host, subtitle: String? = nil, via: String? = nil) -> MonitorRow {
        var r = MonitorRow(id: "r", level: level, title: "row")
        r.subtitle = subtitle
        r.via = via
        return r
    }
}
