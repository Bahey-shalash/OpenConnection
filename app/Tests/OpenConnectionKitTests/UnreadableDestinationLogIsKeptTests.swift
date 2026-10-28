import XCTest
@testable import OpenConnectionKit

/// BUG-MDL-08: a destinations.csv that did not start with the expected header was read as empty and then overwritten.
@MainActor final class UnreadableDestinationLogIsKeptTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("destinations.csv") }
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("oc-unreadable-destinations-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }
    private func keptCopies() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter {
            $0.lastPathComponent.hasPrefix("destinations.csv.unreadable-")
        }
    }
    private func connection(_ id: String) -> MonitorConnection {
        MonitorConnection(
            id: id, processPath: "/usr/bin/curl", host: "api.example.com", remoteAddress: "203.0.113.4", outcome: .allowed,
            firstSeen: Date(timeIntervalSince1970: 100), sent: 1, received: 2)
    }

    func testACSVWithAnotherHeaderIsKeptAndTheUserIsTold() throws {
        let original = Data("program;server;count\ncurl;api.example.com;3\n".utf8)
        try original.write(to: file)
        let log = DestinationLog(fileURL: file)
        XCTAssertTrue(log.records.isEmpty)
        XCTAssertNotNil(log.lastError)
        let kept = try keptCopies()
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(try Data(contentsOf: kept[0]), original)
        // New connections are recorded to a fresh file; the kept copy is not touched, and the notice survives the save.
        log.merge([connection("a")])
        log.saveIfNeeded()
        XCTAssertEqual(try Data(contentsOf: kept[0]), original)
        XCTAssertEqual(DestinationLog.parse(try String(contentsOf: file, encoding: .utf8)).count, 1)
        XCTAssertNotNil(log.lastError)
    }
    func testAFileThatCannotBeReadAsTextIsKept() throws {
        let original = Data([0xff, 0xfe, 0x00, 0x80, 0xc0])
        try original.write(to: file)
        let log = DestinationLog(fileURL: file)
        XCTAssertNotNil(log.lastError)
        XCTAssertEqual(try keptCopies().map { try Data(contentsOf: $0) }, [original])
    }
    func testAMissingFileIsAFirstRunAndAReadableOneLoads() throws {
        let first = DestinationLog(fileURL: file)
        XCTAssertNil(first.lastError)
        XCTAssertTrue(first.records.isEmpty)
        first.merge([connection("a")])
        first.saveIfNeeded()
        let second = DestinationLog(fileURL: file)
        XCTAssertEqual(second.records.count, 1)
        XCTAssertNil(second.lastError)
        XCTAssertEqual(try keptCopies().count, 0)
    }
}
