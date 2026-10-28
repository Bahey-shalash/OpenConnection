import XCTest
@testable import OpenConnectionKit

/// The copies kept before a restore: `before-restore-<time>[-n].lsbackup` and `.app-state.json` pairs, newest eight.
final class DirectoryBackupVaultTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("oc-vault-\(UUID().uuidString)", isDirectory: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }
    private func mode(_ url: URL) throws -> Int? { try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int }
    private func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

    /// Pins invariants.md D28 and M26: the two file names, the owner-only folder and files, and a counter for a repeated second.
    func testACopyIsTwoOwnerOnlyFilesInAnOwnerOnlyFolder() throws {
        let vault = DirectoryBackupVault(directory: folder)
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        let main = try vault.saveCopy(lsbackup: Data("{\"a\":1}".utf8), appState: Data("{\"b\":2}".utf8), now: when)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH.mm.ss"
        let stamp = formatter.string(from: when)
        XCTAssertEqual(main.lastPathComponent, "before-restore-\(stamp).lsbackup")
        XCTAssertEqual(try names(), ["before-restore-\(stamp).app-state.json", "before-restore-\(stamp).lsbackup"])
        XCTAssertEqual(try mode(folder), 0o700)
        XCTAssertEqual(try mode(main), 0o600)
        XCTAssertEqual(try mode(folder.appendingPathComponent("before-restore-\(stamp).app-state.json")), 0o600)
        XCTAssertEqual(try String(contentsOf: main, encoding: .utf8), "{\"a\":1}")
        let second = try vault.saveCopy(lsbackup: Data("{}".utf8), appState: Data("{}".utf8), now: when)
        XCTAssertEqual(second.lastPathComponent, "before-restore-\(stamp)-2.lsbackup", "a second copy in the same second does not overwrite")
        XCTAssertEqual(try names().count, 4)
    }

    /// Pins invariants.md D28 and M26: the newest eight of each kind are kept, so eight pairs, and the oldest pairs go.
    func testTheNewestEightPairsAreKept() throws {
        let vault = DirectoryBackupVault(directory: folder)
        for i in 0..<10 {
            _ = try vault.saveCopy(
                lsbackup: Data("{\"n\":\(i)}".utf8), appState: Data("{\"n\":\(i)}".utf8), now: Date(timeIntervalSince1970: 1_800_000_000 + Double(i) * 10))
        }
        let all = try names()
        XCTAssertEqual(all.filter { $0.hasSuffix(".lsbackup") }.count, 8)
        XCTAssertEqual(all.filter { $0.hasSuffix(".app-state.json") }.count, 8)
        XCTAssertEqual(vault.copies().count, 8)
        let kept = try vault.copies().map { try String(contentsOf: $0, encoding: .utf8) }
        XCTAssertEqual(kept.first, "{\"n\":9}")
        XCTAssertEqual(kept.last, "{\"n\":2}", "the two oldest are gone")
    }
}
