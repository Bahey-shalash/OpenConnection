import FileSystemPort
import Foundation
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// The copies kept before a restore are written and removed through the file-system port, so a failed write can be made to happen.
extension DirectoryBackupVaultTests {
    @Test("a copy before a restore survives a failure and the oldest are removed through the port")
    func copyBeforeARestoreSurvivesAFailureAndTheOldestAreRemovedThroughThePort() throws {
        let folder = URL(fileURLWithPath: "/state")
        let fs = InMemoryFileSystem()
        let vault = DirectoryBackupVault(directory: folder.appendingPathComponent("Backups"), keep: 2, fileSystem: fs)
        for i in 0..<3 {
            _ = try vault.saveCopy(
                lsbackup: Data("{\"n\":\(i)}".utf8), appState: Data("{}".utf8), now: Date(timeIntervalSince1970: 1_800_000_000 + Double(i) * 10))
        }
        #expect(vault.copies().count == 2)
        #expect(try vault.copies().map { String(decoding: try fs.read($0), as: UTF8.self) } == ["{\"n\":2}", "{\"n\":1}"])
        fs.failNext(.replace)
        #expect(throws: (any Error).self) {
            try vault.saveCopy(lsbackup: Data("{}".utf8), appState: Data("{}".utf8), now: Date(timeIntervalSince1970: 1_900_000_000))
        }
        #expect(vault.copies().count == 2, "nothing was removed by the failed save")
        #expect(try fs.attributes(folder.appendingPathComponent("Backups")).mode == 0o700)
    }
}
