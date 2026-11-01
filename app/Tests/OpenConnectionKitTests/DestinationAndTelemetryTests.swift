import XCTest
import PolicyCore
@testable import OpenConnectionKit

@MainActor final class DestinationLogTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("oc-destinations-\(UUID().uuidString)", isDirectory: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }
    private func connection(
        _ id: String, _ path: String = "/Applications/App.app/Contents/MacOS/App", host: String? = "api.example.com", ip: String = "203.0.113.4",
        outcome: MonitorOutcome = .allowed, sent: UInt64 = 10, received: UInt64 = 20, at seconds: TimeInterval = 100
    ) -> MonitorConnection {
        MonitorConnection(
            id: id, processPath: path, host: host, remoteAddress: ip, outcome: outcome, firstSeen: Date(timeIntervalSince1970: seconds), sent: sent,
            received: received)
    }

    func testOneRowPerProgramAndServerCountingEachConnectionOnce() {
        let log = DestinationLog(fileURL: nil)
        log.merge([connection("a"), connection("b", outcome: .denied, at: 200)])
        log.merge([connection("a", sent: 15, received: 50)])  // the same connection again, with more bytes
        XCTAssertEqual(log.records.count, 1)
        let r = log.records[0]
        XCTAssertEqual(r.connections, 2)
        XCTAssertEqual(r.denied, 1)
        XCTAssertEqual(r.bytesSent, 25)
        XCTAssertEqual(r.bytesReceived, 70)
        XCTAssertEqual(r.lastOutcome, .denied)
        XCTAssertEqual(r.addresses, ["203.0.113.4"])
        XCTAssertEqual(r.ports, [443])
        log.merge([connection("c", "/usr/bin/curl"), connection("d", host: nil, ip: "198.51.100.7")])
        XCTAssertEqual(log.records.count, 3, "another program, and a server known only by address, get rows of their own")
    }
    func testTheCSVRoundTripsAndQuotesWhatSpreadsheetsWouldMisread() {
        let log = DestinationLog(fileURL: nil)
        log.merge([connection("a", "/Applications/Odd, \"Name\".app/Contents/MacOS/=cmd", host: "x.example")])
        let text = DestinationLog.csv(log.records)
        XCTAssertTrue(text.hasPrefix(DestinationLog.header.joined(separator: ",") + "\n"))
        XCTAssertTrue(text.contains("'=cmd"), "a leading = is neutralised")
        let back = DestinationLog.parse(text)
        XCTAssertEqual(back, log.records)
    }
    func testARelaunchKeepsTheRowsAndDoesNotCountTheSameConnectionsAgain() throws {
        let url = folder.appendingPathComponent("destinations.csv")
        let first = DestinationLog(fileURL: url)
        first.merge([connection("a"), connection("b")])
        first.saveIfNeeded()
        XCTAssertNil(first.lastError)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let second = DestinationLog(fileURL: url)
        XCTAssertEqual(second.records.count, 1)
        XCTAssertEqual(second.records[0].connections, 2)
        second.merge([connection("a", sent: 12, received: 20), connection("e")])
        XCTAssertEqual(second.records[0].connections, 3, "only the new connection is counted")
        XCTAssertEqual(second.records[0].bytesSent, 10 + 10 + 2 + 10)
    }
}

@MainActor final class TelemetryBlocklistTests: XCTestCase {
    /// The repository's shipped lists (the app bundle carries the same folder).
    private var listsFolder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("blocklists")
    }
    func testEveryShippedListParsesWithoutRejectedLines() throws {
        for item in BuiltInBlocklists.catalogue {
            let parsed = try BlocklistParser.parse(try BuiltInBlocklists.data(for: item, in: listsFolder))
            XCTAssertTrue(parsed.rejectedLineNumbers.isEmpty, "\(item.id): lines \(parsed.rejectedLineNumbers)")
            XCTAssertFalse(parsed.domains.isEmpty, item.id)
        }
    }
    func testInstallingAddsEachListOnceWithItsDefaultAndRefreshKeepsTheChoice() throws {
        let store = makeStore()
        XCTAssertEqual(try store.installMissingBuiltInBlocklists(from: listsFolder), BuiltInBlocklists.catalogue.count)
        XCTAssertEqual(try store.installMissingBuiltInBlocklists(from: listsFolder), 0)
        let apple = try XCTUnwrap(store.repository.builtInGroup("apple"))
        let google = try XCTUnwrap(store.repository.builtInGroup("google"))
        XCTAssertFalse(apple.enabled, "Apple analytics starts switched off")
        XCTAssertTrue(google.enabled)
        XCTAssertEqual(store.repository.groupMetadata[google.id]?.kind, .builtIn)
        try store.repository.setGroupEnabled(false, groupID: google.id)
        _ = try store.repository.installBuiltIn(try XCTUnwrap(BuiltInBlocklists.catalogue.first { $0.id == "google" }), from: listsFolder)
        XCTAssertEqual(store.repository.builtInGroup("google")?.enabled, false, "a refresh keeps the person's choice")
        XCTAssertFalse(store.rules(inGroup: google.id).isEmpty)
    }
    func testAProfileCanLetABlocklistThrough() throws {
        let store = makeStore()
        try store.installMissingBuiltInBlocklists(from: listsFolder)
        let ms = try XCTUnwrap(store.repository.builtInGroup("microsoft"))
        let work = Profile(id: "work", name: "Work", mode: .silentAllow)
        try store.addProfile(work)
        try store.repository.setGroup(ms.id, disabled: true, inProfile: work.id)
        XCTAssertTrue(store.repository.group(ms.id, appliesIn: nil))
        XCTAssertFalse(store.repository.group(ms.id, appliesIn: work.id))
        let rule = try XCTUnwrap(store.rules(inGroup: ms.id).first)
        XCTAssertTrue(store.isActive(rule))
        store.activeProfileID = work.id
        XCTAssertFalse(store.isActive(rule), "inactive while the Work profile is active")
        try store.repository.setGroup(ms.id, disabled: false, inProfile: work.id)
        XCTAssertTrue(store.isActive(rule))
    }
}
