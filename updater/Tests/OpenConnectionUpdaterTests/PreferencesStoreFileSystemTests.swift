import FileSystemPort
import PortsTestSupport
import XCTest

@testable import OpenConnectionUpdater

/// DIP-UPD-03: the preferences store on the in-memory file system, where a failing disk can be scripted.
final class PreferencesStoreFileSystemTests: XCTestCase {
    let directory = URL(fileURLWithPath: "/state/Updates")
    var file: URL { directory.appendingPathComponent("updates.json") }
    let fileSystem = InMemoryFileSystem()

    private func store() -> FilePreferencesStore { FilePreferencesStore(url: file, fileSystem: fileSystem) }
    private func dated(_ seconds: TimeInterval) -> UpdatePreferences {
        var value = UpdatePreferences()
        value.newestFeedDate = Date(timeIntervalSince1970: seconds)
        return value
    }

    func testSaveCreatesTheFolderAndRoundTrips() throws {
        try store().saveOrThrow(dated(1_800_000_000))
        XCTAssertEqual(try store().loadOrThrow().newestFeedDate, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(try fileSystem.attributes(file).mode, 0o644)
    }

    func testAWriteThatTearsLeavesTheOldStateAndIsReported() throws {
        try store().saveOrThrow(dated(1_800_000_000))
        fileSystem.tearNextReplace()
        XCTAssertThrowsError(try store().saveOrThrow(dated(1_800_001_000))) { error in
            guard case UpdateError.preferencesUnwritable = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(try store().loadOrThrow().newestFeedDate, Date(timeIntervalSince1970: 1_800_000_000))
    }

    func testAFailingFolderCreationIsReportedAsUnwritable() {
        fileSystem.failNext(.createDirectory, with: .permissionDenied(directory.path))
        XCTAssertThrowsError(try store().saveOrThrow(dated(1))) { error in
            guard case UpdateError.preferencesUnwritable = error else { return XCTFail("\(error)") }
        }
    }

    func testAnUnreadableFileRefusesTheCheckAndIsNeverOverwrittenByBestEffortSaves() throws {
        try store().saveOrThrow(dated(1_800_000_000))
        let before = try fileSystem.read(file)
        fileSystem.failNext(.read, at: file, with: .permissionDenied(file.path))
        XCTAssertThrowsError(try store().loadOrThrow()) { error in
            guard case UpdateError.preferencesUnreadable = error else { return XCTFail("\(error)") }
        }
        fileSystem.failNext(.read, at: file, with: .io("disk error", code: 5))
        store().save(dated(5))
        XCTAssertEqual(try fileSystem.read(file), before)
    }

    func testACorruptFileIsUnreadableNotDefaults() throws {
        fileSystem.seed(file, Data("{\"newestFeedDate\": tru".utf8))
        XCTAssertThrowsError(try store().loadOrThrow()) { error in
            guard case UpdateError.preferencesUnreadable = error else { return XCTFail("\(error)") }
        }
        store().save(UpdatePreferences())
        XCTAssertEqual(try fileSystem.read(file), Data("{\"newestFeedDate\": tru".utf8))
        XCTAssertEqual(store().load(), UpdatePreferences(), "display falls back to defaults")
    }

    func testAMissingFileIsAFirstRun() throws {
        XCTAssertEqual(try store().loadOrThrow(), UpdatePreferences())
    }
}
