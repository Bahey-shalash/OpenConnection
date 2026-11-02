import Foundation
import TrafficStats
@testable import OpenConnectionKit

/// Records, statuses and connections for the Destinations screen suites (`DestinationsScreenStateTests`, `DestinationRowTests`,
/// `DestinationsScreenModelTests`).
enum DestinationsScreenFakes {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)

    static func record(
        _ server: String = "api.example.com", path: String = "/bin/app", country: String? = nil, city: String? = nil
    ) -> DestinationRecord {
        var r = DestinationRecord(
            key: DestinationRecord.key(process: path, destination: server), processPath: path, destination: server, firstSeen: t0, lastSeen: t0)
        r.country = country
        r.city = city
        return r
    }

    static func status(_ kind: DestinationStatus.Kind) -> DestinationStatus {
        DestinationStatus(kind: kind, blocklistName: nil, ruleID: nil, detail: "")
    }

    static func connection(_ id: String, _ host: String) -> MonitorConnection {
        MonitorConnection(id: id, processPath: "/Applications/App.app/Contents/MacOS/App", host: host, remoteAddress: "203.0.113.4", firstSeen: t0)
    }
}
