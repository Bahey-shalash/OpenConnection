import UniformTypeIdentifiers
@testable import OpenConnectionKit
import Foundation
import Testing

/// The restore wizard's open panel must accept a `.lsbackup` file, and every backup type saves with that extension.
struct BackupFileTypeTests {
    @Test("every backup type saves with the lsbackup extension")
    func everyBackupTypeSavesWithTheLsbackupExtension() {
        #expect(!UTType.configurationBackupTypes.isEmpty)
        for type in UTType.configurationBackupTypes { #expect(type.preferredFilenameExtension == "lsbackup", "\(type.identifier)") }
    }
}
