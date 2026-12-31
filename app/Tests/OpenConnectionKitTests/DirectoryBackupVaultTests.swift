import Foundation
import SharedTestSupport
import Testing
@testable import OpenConnectionKit

/// The copies kept before a restore: `before-restore-<time>[-n].lsbackup` and `.app-state.json` pairs, newest eight.
struct DirectoryBackupVaultTests {
    private let scratch = ScratchFolder("vault")
    private var folder: URL { scratch.url.appendingPathComponent("vault", isDirectory: true) }
    private func mode(_ url: URL) throws -> Int? { try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int }
    private func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

    /// Pins invariants.md D28 and M26: the two file names, the owner-only folder and files, and a counter for a repeated second.
    @Test("a copy is two owner-only files in an owner-only folder")
    func copyIsTwoOwnerOnlyFilesInAnOwnerOnlyFolder() throws {
        let vault = DirectoryBackupVault(directory: folder)
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        let main = try vault.saveCopy(lsbackup: Data("{\"a\":1}".utf8), appState: Data("{\"b\":2}".utf8), now: when)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH.mm.ss"
        let stamp = formatter.string(from: when)
        #expect(main.lastPathComponent == "before-restore-\(stamp).lsbackup")
        #expect(try names() == ["before-restore-\(stamp).app-state.json", "before-restore-\(stamp).lsbackup"])
        #expect(try mode(folder) == 0o700)
        #expect(try mode(main) == 0o600)
        #expect(try mode(folder.appendingPathComponent("before-restore-\(stamp).app-state.json")) == 0o600)
        #expect(try String(contentsOf: main, encoding: .utf8) == "{\"a\":1}")
        let second = try vault.saveCopy(lsbackup: Data("{}".utf8), appState: Data("{}".utf8), now: when)
        #expect(second.lastPathComponent == "before-restore-\(stamp)-2.lsbackup", "a second copy in the same second does not overwrite")
        #expect(try names().count == 4)
    }

    /// Pins invariants.md D28 and M26: the newest eight of each kind are kept, so eight pairs, and the oldest pairs go.
    @Test("the newest eight pairs are kept")
    func newestEightPairsAreKept() throws {
        let vault = DirectoryBackupVault(directory: folder)
        for i in 0..<10 {
            _ = try vault.saveCopy(
                lsbackup: Data("{\"n\":\(i)}".utf8), appState: Data("{\"n\":\(i)}".utf8), now: Date(timeIntervalSince1970: 1_800_000_000 + Double(i) * 10))
        }
        let all = try names()
        #expect(all.filter { $0.hasSuffix(".lsbackup") }.count == 8)
        #expect(all.filter { $0.hasSuffix(".app-state.json") }.count == 8)
        #expect(vault.copies().count == 8)
        let kept = try vault.copies().map { try String(contentsOf: $0, encoding: .utf8) }
        #expect(kept.first == "{\"n\":9}")
        #expect(kept.last == "{\"n\":2}", "the two oldest are gone")
    }

    /// Pins invariants.md D28 and M26 (moved here from `BackupControllerTests`): the listing is newest first and a kept copy is owner-only.
    @Test("the vault keeps the newest eight copies, lists them newest first and keeps them owner-only")
    func vaultKeepsTheNewestEightCopies() throws {
        let vault = DirectoryBackupVault(directory: folder)
        for i in 0..<11 {
            _ = try vault.saveCopy(
                lsbackup: Data("{\"n\":\(i)}".utf8), appState: Data("{}".utf8), now: Date(timeIntervalSince1970: 1_800_000_000 + Double(i) * 10))
        }
        let kept = vault.copies()
        #expect(kept.count == 8)
        #expect(try String(contentsOf: kept[0], encoding: .utf8) == "{\"n\":10}", "newest first")
        let attrs = try FileManager.default.attributesOfItem(atPath: kept[0].path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    /// With a 150,000-name list one pair was 100 MB, and eight of them were kept.
    @Test("large copies are kept only up to a total size, and always the newest two")
    func largeCopiesAreLimited() throws {
        for (limit, expected) in [(350, 3), (10, 2)] {
            let vault = DirectoryBackupVault(directory: folder.appendingPathComponent("\(limit)"), mostBytes: limit)
            for i in 0..<6 {
                _ = try vault.saveCopy(
                    lsbackup: Data(repeating: 1, count: 90), appState: Data(repeating: 2, count: 10),
                    now: Date(timeIntervalSince1970: 1_800_000_000 + Double(i) * 10))
            }
            #expect(vault.copies().count == expected)
            #expect(try FileManager.default.contentsOfDirectory(atPath: vault.directory.path).count == 2 * expected, "both files of a pair go")
        }
    }
}
