import UniformTypeIdentifiers
@testable import OpenConnectionKit
import Foundation
import Testing
import SharedTestSupport

/// The restore wizard's open panel must accept a `.lsbackup` file whatever type the system gives it. Where the vendor's app
/// is or was installed (as on the owner's Mac and the test VM) the system types the file as the vendor's backup type, which
/// conforms to XML; the panel used to accept only types conforming to JSON and greyed the file out. The type comes from the
/// system's Launch Services database, so this is an integration suite.
@Suite(.tags(.integration))
struct BackupFileTypeIntegrationTests {
    private let scratch = ScratchFolder("backup-type")
    @Test("the open panel accepts a lsbackup file whatever type the system gives it")
    func openPanelAcceptsALsbackupFileWhateverTypeTheSystemGivesIt() throws {
        let folder = try scratch.directory()
        let file = folder.appendingPathComponent("Backup.lsbackup")
        try Data(#"{"rules":[]}"#.utf8).write(to: file)
        let type = try #require(file.resourceValues(forKeys: [.contentTypeKey]).contentType)
        #expect(UTType.restorableBackupTypes.contains { type.conforms(to: $0) }, "\(type.identifier) is not accepted")
    }
}
