import Foundation
import Testing
@testable import PolicyCore

/// `LSBackupKeys`: the key lists of the `.lsbackup` specification.
struct LSBackupKeysTests {
    private func data(_ text: String) -> Data { LSBackupFixture.data(text) }
    private func object(_ data: Data) throws -> [String: Any] { try LSBackupFixture.object(data) }
    private func sampleConfiguration() -> Configuration { LSBackupFixture.sampleConfiguration() }
    private let now = LSBackupFixture.now

    @Test("the key lists match the specification")
    func theKeyListsMatchTheSpecification() {
        #expect(LSBackupKeys.topLevel.count == 21)
        #expect(Set(LSBackupKeys.topLevel).count == 21)
        #expect(LSBackupKeys.rule.count == 38)
        #expect(Set(LSBackupKeys.rule).count == 38)
        #expect(Set(LSBackupKeys.backupOnlyRule).isSubset(of: Set(LSBackupKeys.rule)))
        // The spec's "B" column marks 18 keys (not 14).
        #expect(LSBackupKeys.backupOnlyRule.count == 18)
        #expect(LSBackup.writerBundleVersion == 8015)
    }

    // MARK: Reading a backup written from the spec
}
