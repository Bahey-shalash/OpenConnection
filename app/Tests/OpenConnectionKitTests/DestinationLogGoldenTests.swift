import XCTest
import PolicyCore
import PolicyService
@testable import OpenConnectionKit
import PolicyWire

/// `destinations.csv` (RFC 4180, opened by users in spreadsheets) and `destinations.state.json` (which connections were counted).
@MainActor final class DestinationLogGoldenTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("oc-destination-golden-\(UUID().uuidString)", isDirectory: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + seconds) }
    private func fixedConnections() -> [MonitorConnection] {
        var located = MonitorConnection(
            id: "c1", processPath: "/Applications/Zed.app/Contents/MacOS/Zed", host: "api.example.com", remoteAddress: "203.0.113.4", remotePort: 443,
            outcome: .allowed, ruleID: "RULE-A", firstSeen: at(0), lastSeen: at(60), sent: 1_000, received: 5_000)
        located.location = TrafficLocation(kind: .located, countryCode: "DE", city: "Berlin", latitude: 52.5, longitude: 13.4)
        let second = MonitorConnection(
            id: "c2", processPath: "/Applications/Zed.app/Contents/MacOS/Zed", host: "api.example.com", remoteAddress: "203.0.113.5", remotePort: 8443,
            outcome: .denied, firstSeen: at(30), lastSeen: at(90), sent: 10, received: 20)
        let odd = MonitorConnection(
            id: "c3", processPath: "/usr/local/bin/=cmd, \"odd\"", host: "x.example.net", remoteAddress: "198.51.100.1", remotePort: 80, outcome: .allowed,
            firstSeen: at(5), lastSeen: at(6), sent: 1, received: 2)
        var local = MonitorConnection(
            id: "c4", processPath: "/usr/bin/alpha", host: nil, remoteAddress: "192.168.1.10", remotePort: 22, outcome: .allowed, firstSeen: at(1),
            lastSeen: at(2), sent: 3, received: 4)
        local.location = TrafficLocation.local
        return [located, second, odd, local]
    }
    private func recordedLog() -> (DestinationLog, URL) {
        let url = folder.appendingPathComponent("destinations.csv")
        let log = DestinationLog(fileURL: url)
        log.merge(fixedConnections())
        log.saveIfNeeded()
        return (log, url)
    }
    private func mode(_ url: URL) throws -> Int? { try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int }

    /// Pins invariants.md D43: header, column order, `\n` line ends, ISO 8601 dates, quoting, formula guard and the row order, byte for byte.
    func testTheCSVMatchesTheCommittedFile() throws {
        let (_, url) = recordedLog()
        let data = try Data(contentsOf: url)
        try GoldenFile.assertMatches(data, "DestinationLog", "destinations.csv")
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix(DestinationLog.header.joined(separator: ",") + "\n"))
        XCTAssertEqual(
            DestinationLog.header.joined(separator: ","),
            "process,process_path,destination,addresses,ports,first_seen,last_seen,connections,denied,"
                + "bytes_sent,bytes_received,last_verdict,country,city,rule_id"
        )
        XCTAssertFalse(text.contains("\r"))
        XCTAssertTrue(text.contains("2027-01-15T08:00:00Z"), "internet date-time without fractions")
        XCTAssertTrue(text.contains("203.0.113.4 203.0.113.5") || text.contains("203.0.113.5 203.0.113.4"), "addresses are space-separated")
        XCTAssertTrue(text.contains("443 8443"), "ports are space-separated and sorted")
    }

    /// Pins invariants.md D43: rows are sorted by process name (case-insensitively) then destination.
    func testRowsAreSortedByProcessNameThenDestination() {
        let (log, _) = recordedLog()
        let ordered = DestinationLog.parse(DestinationLog.csv(log.records)).map { "\($0.processName)|\($0.destination)" }
        XCTAssertEqual(ordered, ["=cmd, \"odd\"|x.example.net", "alpha|192.168.1.10", "Zed|api.example.com"])
    }

    /// Pins invariants.md D43: the committed file loads with every column and a re-save reproduces it.
    func testTheCommittedCSVLoadsAndResavesIdentically() throws {
        let golden = try GoldenFile.read("DestinationLog", "destinations.csv")
        let url = folder.appendingPathComponent("destinations.csv")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try golden.write(to: url)
        let log = DestinationLog(fileURL: url)
        XCTAssertNil(log.lastError)
        let zed = try XCTUnwrap(log.records.first { $0.processName == "Zed" })
        XCTAssertEqual(zed.destination, "api.example.com")
        XCTAssertEqual(zed.addresses, ["203.0.113.4", "203.0.113.5"])
        XCTAssertEqual(zed.ports, [443, 8443])
        XCTAssertEqual(zed.connections, 2)
        XCTAssertEqual(zed.denied, 1)
        XCTAssertEqual(zed.bytesSent, 1_010)
        XCTAssertEqual(zed.bytesReceived, 5_020)
        XCTAssertEqual(zed.firstSeen, at(0))
        XCTAssertEqual(zed.lastSeen, at(90))
        XCTAssertEqual(zed.lastOutcome, .denied)
        XCTAssertEqual(zed.country, "DE")
        XCTAssertEqual(zed.city, "Berlin")
        XCTAssertEqual(zed.lastRuleID, "RULE-A")
        let odd = try XCTUnwrap(log.records.first { $0.destination == "x.example.net" })
        XCTAssertEqual(odd.processPath, "/usr/local/bin/=cmd, \"odd\"", "the leading-character guard and the quotes are undone")
        XCTAssertEqual(try XCTUnwrap(log.records.first { $0.destination == "192.168.1.10" }).country, "local")
        XCTAssertEqual(Data(DestinationLog.csv(log.records).utf8), golden)
    }

    /// Pins invariants.md D43: the folder is 0700, the files are 0600, and the names are `destinations.csv` and `destinations.state.json`.
    func testTheFilesAreOwnerOnlyAndNamedAsDocumented() throws {
        let (_, url) = recordedLog()
        XCTAssertEqual(try mode(folder), 0o700)
        XCTAssertEqual(try mode(url), 0o600)
        let state = folder.appendingPathComponent("destinations.state.json")
        XCTAssertEqual(try mode(state), 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["destinations.csv", "destinations.state.json"])
        XCTAssertTrue(DestinationLog.defaultURL.path.hasSuffix("/OpenConnection/destinations.csv"))
    }

    /// Pins invariants.md D44: the state file has `counted {id: {key, sent, received}}` and `order [id]`, and matches the committed file.
    func testTheStateFileHasTheThreeKeysAndMatchesTheCommittedFile() throws {
        _ = recordedLog()
        let written = try Data(contentsOf: folder.appendingPathComponent("destinations.state.json"))
        // The writer's dictionary order is not stable, so the committed copy has sorted keys and is compared as a value.
        let canonical = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: written), options: [.sortedKeys])
        try GoldenFile.assertMatches(canonical, "DestinationLog", "destinations.state.json")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: written) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["counted", "order"])
        let counted = try XCTUnwrap(object["counted"] as? [String: [String: Any]])
        XCTAssertEqual(Set(counted.keys), ["c1", "c2", "c3", "c4"])
        XCTAssertEqual(Set(try XCTUnwrap(counted["c1"]).keys), ["key", "sent", "received"])
        XCTAssertEqual(counted["c1"]?["sent"] as? Int, 1_000)
        XCTAssertEqual(object["order"] as? [String], ["c1", "c2", "c3", "c4"])
    }

    /// Pins invariants.md D44: with the committed pair a relaunch does not count the same connections again.
    func testTheCommittedPairStopsARelaunchFromCountingAgain() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try GoldenFile.read("DestinationLog", "destinations.csv").write(to: folder.appendingPathComponent("destinations.csv"))
        try GoldenFile.read("DestinationLog", "destinations.state.json").write(to: folder.appendingPathComponent("destinations.state.json"))
        let log = DestinationLog(fileURL: folder.appendingPathComponent("destinations.csv"))
        log.merge(fixedConnections())
        let zed = try XCTUnwrap(log.records.first { $0.processName == "Zed" })
        XCTAssertEqual(zed.connections, 2, "c1 and c2 were counted before")
        XCTAssertEqual(zed.bytesSent, 1_010)
        var grown = fixedConnections()[0]
        grown.sent = 1_500
        log.merge([grown])
        XCTAssertEqual(try XCTUnwrap(log.records.first { $0.processName == "Zed" }).bytesSent, 1_510, "only the growth is added")
    }

    /// Pins invariants.md D44: at most 50,000 connections are tracked; past that the oldest half is dropped.
    func testAtMostFiftyThousandConnectionsAreTrackedAndTheOldestHalfGoes() throws {
        let url = folder.appendingPathComponent("destinations.csv")
        let log = DestinationLog(fileURL: url)
        var batch: [MonitorConnection] = []
        for i in 0..<50_001 {
            batch.append(MonitorConnection(id: "n\(i)", processPath: "/bin/app", host: "h.example.com", remoteAddress: "203.0.113.9", firstSeen: at(0)))
        }
        log.merge(batch)
        log.saveIfNeeded()
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("destinations.state.json"))) as? [String: Any])
        let order = try XCTUnwrap(object["order"] as? [String])
        XCTAssertEqual(order.count, 25_001)
        XCTAssertEqual(order.first, "n25000")
        XCTAssertEqual(order.last, "n50000")
        XCTAssertEqual((object["counted"] as? [String: Any])?.count, 25_001)
    }
}
