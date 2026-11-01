import FileSystemPort
import PolicyCore
import PortsTestSupport
import XCTest

@testable import OpenConnectionKit

/// The stores that persist the app's state (the configuration file, the destination log, the copies kept before a restore) write through the
/// file-system port, so each failure path can be made to happen: a write that tears, a file that cannot be read, a rename that is refused.
@MainActor final class StoresUseTheFileSystemPortTests: XCTestCase {
    private let folder = URL(fileURLWithPath: "/state")
    private func connection(_ id: String) -> MonitorConnection {
        MonitorConnection(
            id: id, processPath: "/usr/bin/curl", host: "api.example.com", remoteAddress: "203.0.113.4", outcome: .allowed,
            firstSeen: Date(timeIntervalSince1970: 100), sent: 1, received: 2)
    }

    func testTheDestinationLogIsWrittenOwnerOnlyAndATornWriteLeavesTheOldFile() throws {
        let fs = InMemoryFileSystem()
        let url = folder.appendingPathComponent("destinations.csv")
        let log = DestinationLog(fileURL: url, clock: ManualClock(), fileSystem: fs)
        log.merge([connection("a")])
        log.saveIfNeeded()
        XCTAssertNil(log.lastError)
        XCTAssertEqual(try fs.attributes(url).mode, 0o600)
        XCTAssertEqual(try fs.attributes(folder).mode, 0o700)
        XCTAssertTrue(fs.exists(folder.appendingPathComponent("destinations.state.json")))
        let before = try fs.read(url)
        log.merge([connection("b")])
        fs.tearNextReplace()
        log.saveIfNeeded()
        XCTAssertEqual(log.lastError?.hasPrefix("Could not write destinations.csv: "), true, log.lastError ?? "")
        XCTAssertEqual(try fs.read(url), before, "the old file is intact")
        log.saveIfNeeded()
        XCTAssertNil(log.lastError, "the next save writes it")
        XCTAssertNotEqual(try fs.read(url), before)
    }

    func testAnUnreadableDestinationLogIsMovedAsideOnTheClocksTimeAndAFailedMoveBlocksSaving() throws {
        let fs = InMemoryFileSystem()
        let url = folder.appendingPathComponent("destinations.csv")
        fs.seed(url, Data("not a destination file\n".utf8))
        let log = DestinationLog(fileURL: url, clock: ManualClock(now: Date(timeIntervalSince1970: 1_800_000_000)), fileSystem: fs)
        XCTAssertEqual(log.lastError?.contains("destinations.csv.unreadable-20270115T080000Z"), true, log.lastError ?? "")
        XCTAssertFalse(fs.exists(url))
        XCTAssertTrue(fs.exists(folder.appendingPathComponent("destinations.csv.unreadable-20270115T080000Z")))

        let stuck = InMemoryFileSystem()
        stuck.seed(url, Data("not a destination file\n".utf8))
        stuck.failNext(.move)
        let blocked = DestinationLog(fileURL: url, clock: ManualClock(), fileSystem: stuck)
        XCTAssertEqual(blocked.lastError?.contains("could not be moved aside"), true, blocked.lastError ?? "")
        blocked.merge([connection("a")])
        blocked.saveIfNeeded()
        XCTAssertEqual(try stuck.read(url), Data("not a destination file\n".utf8), "the file that could not be read is not overwritten")
    }

    func testTheConfigurationFileFailsLikeAnyOtherFile() throws {
        let fs = InMemoryFileSystem()
        let url = folder.appendingPathComponent("configuration.json")
        fs.seed(url, Data("{".utf8))
        let store = makeStore(persistence: JSONFilePersistence(url: url, fileSystem: fs))
        XCTAssertNotNil(store.repository.lastError, "a file that cannot be decoded is reported")
        XCTAssertFalse(fs.exists(url))
        XCTAssertEqual(fs.paths.filter { $0.contains("configuration.json.unreadable-") }.count, 1)
        try store.add(domainRule(.allow, "example.com", id: "a"))
        XCTAssertEqual(try JSONFilePersistence(url: url, fileSystem: fs).load()?.configuration.policy.rules.map(\.id), ["a"])
        XCTAssertEqual(try fs.attributes(url).mode, 0o600)

        fs.failNext(.read, at: url, with: .permissionDenied(url.path))
        XCTAssertThrowsError(try JSONFilePersistence(url: url, fileSystem: fs).load()) { XCTAssertEqual($0 as? FileSystemError, .permissionDenied(url.path)) }
    }

    func testACopyBeforeARestoreSurvivesAFailureAndTheOldestAreRemovedThroughThePort() throws {
        let fs = InMemoryFileSystem()
        let vault = DirectoryBackupVault(directory: folder.appendingPathComponent("Backups"), keep: 2, fileSystem: fs)
        for i in 0..<3 {
            _ = try vault.saveCopy(
                lsbackup: Data("{\"n\":\(i)}".utf8), appState: Data("{}".utf8), now: Date(timeIntervalSince1970: 1_800_000_000 + Double(i) * 10))
        }
        XCTAssertEqual(vault.copies().count, 2)
        XCTAssertEqual(try vault.copies().map { String(decoding: try fs.read($0), as: UTF8.self) }, ["{\"n\":2}", "{\"n\":1}"])
        fs.failNext(.replace)
        XCTAssertThrowsError(try vault.saveCopy(lsbackup: Data("{}".utf8), appState: Data("{}".utf8), now: Date(timeIntervalSince1970: 1_900_000_000)))
        XCTAssertEqual(vault.copies().count, 2, "nothing was removed by the failed save")
        XCTAssertEqual(try fs.attributes(folder.appendingPathComponent("Backups")).mode, 0o700)
    }
}
