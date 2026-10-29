import XCTest
import UniformTypeIdentifiers
@testable import OpenConnectionKit

/// The restore wizard's open panel must accept a `.lsbackup` file whatever type the system gives it. Where the vendor's app
/// is or was installed (as on the owner's Mac and the test VM) the system types the file as the vendor's backup type, which
/// conforms to XML; the panel used to accept only types conforming to JSON and greyed the file out.
final class BackupFileTypeTests: XCTestCase {
    func testTheOpenPanelAcceptsALsbackupFileWhateverTypeTheSystemGivesIt() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Backup.lsbackup")
        try Data(#"{"rules":[]}"#.utf8).write(to: file)
        let type = try XCTUnwrap(file.resourceValues(forKeys: [.contentTypeKey]).contentType)
        XCTAssertTrue(UTType.restorableBackupTypes.contains { type.conforms(to: $0) }, "\(type.identifier) is not accepted")
    }

    func testEveryBackupTypeSavesWithTheLsbackupExtension() {
        XCTAssertFalse(UTType.configurationBackupTypes.isEmpty)
        for type in UTType.configurationBackupTypes { XCTAssertEqual(type.preferredFilenameExtension, "lsbackup", type.identifier) }
    }
}
