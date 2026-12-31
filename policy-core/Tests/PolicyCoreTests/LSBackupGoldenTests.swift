import Foundation
import SharedTestSupport
import Testing
@testable import PolicyCore

/// `.lsbackup` import and export against committed files: the configuration and report a hand-written backup becomes, and the exact
/// bytes the exporter writes for the golden configuration, with and without the OpenConnection extension keys (CC-CORE-06).
struct LSBackupGoldenTests {
    private static let topic = "LSBackup"

    private struct Imported: Codable {
        var configuration: Configuration
        var defaultProfileID: String?
        var report: LSBackupReport
    }
    private func export(extensions: Bool) throws -> LSBackupExportResult {
        try LSBackup.export(
            GoldenConfiguration.make(),
            options: LSBackupExportOptions(exportDate: GoldenConfiguration.exportDate, includeCloneExtensions: extensions, defaultProfileID: "home"))
    }

    /// Pins invariants.md M02, M03, M04, M06, M07 and M08: the configuration and report of `spec.lsbackup` are the golden byte for byte.
    @Test("the import of spec.lsbackup matches the golden")
    func theImportOfSpecLsbackupMatchesTheGolden() throws {
        let result = try LSBackup.import(
            try GoldenFile.read(Self.topic, "spec.lsbackup"), options: LSBackupImportOptions(now: GoldenConfiguration.exportDate))
        try result.configuration.validate()
        let produced = try GoldenJSON.data(Imported(configuration: result.configuration, defaultProfileID: result.defaultProfileID, report: result.report))
        try GoldenFile.expectBytes(produced, Self.topic, "spec.import.json")
        #expect(result.report.sourceRuleCount == 12)
        let ids = result.configuration.policy.rules.map(\.id)
        #expect(ids.filter { $0 == "user-chosen-id" }.count == 1, "the first x-openconnection-id is kept")
        #expect(ids.filter { !$0.hasPrefix("lsbackup-") } == ["user-chosen-id"], "a repeated one is replaced by a content-derived ID")
        #expect(result.report.findings.contains { $0.key == LSBackupKeys.cloneRuleID && $0.kind == .note })
    }

    @Test("a rule ID over the limit is replaced by a content-derived one")
    func aRuleIDOverTheLimitIsReplaced() throws {
        let long = String(repeating: "x", count: PolicyValidator.maximumIDBytes + 1)
        let backup = String(decoding: try GoldenFile.read(Self.topic, "spec.lsbackup"), as: UTF8.self).replacingOccurrences(of: "user-chosen-id", with: long)
        let result = try LSBackup.import(Data(backup.utf8), options: LSBackupImportOptions(now: GoldenConfiguration.exportDate))
        #expect(result.configuration.policy.rules.allSatisfy { $0.id.hasPrefix("lsbackup-") })
        #expect(result.report.findings.contains { $0.message.hasPrefix("an overlong x-openconnection-id") })
    }

    /// Pins invariants.md D29 and M10: the standard export of the golden configuration is the golden byte for byte, and decoding then
    /// encoding the committed file reproduces it.
    @Test("the standard export matches the golden both ways")
    func theStandardExportMatchesTheGoldenBothWays() throws {
        let exported = try export(extensions: false)
        try GoldenFile.expectBytes(exported.data, Self.topic, "golden-configuration.lsbackup")
        try GoldenFile.expectBytes(try GoldenJSON.data(exported.report), Self.topic, "golden-configuration.export-report.json")
        let committed = try GoldenFile.read(Self.topic, "golden-configuration.lsbackup")
        #expect(try LSBackup.encode(try LSBackup.decode(committed).document) == committed)
        let top = try #require(JSONSerialization.jsonObject(with: committed) as? [String: Any])
        #expect(top["bundleVersion"] as? Int == 8015)
        #expect(!(top.keys.contains { $0.hasPrefix("x-openconnection") }), "no extension keys in a standard export")
        let text = String(decoding: committed, as: UTF8.self)
        #expect(text.hasPrefix("{\n  \""), "pretty printed")
        #expect(!text.contains("\\/"), "slashes are not escaped")
    }

    /// Pins invariants.md D29 and M10: the lossless export (`x-openconnection*` keys) is the golden byte for byte, and restoring the
    /// committed file gives back every rule it carried with its own ID, the modes, the priorities and the policy switches.
    @Test("the lossless export matches the golden and restores every carried rule")
    func theLosslessExportMatchesTheGoldenAndRestoresEveryCarriedRule() throws {
        let exported = try export(extensions: true)
        try GoldenFile.expectBytes(exported.data, Self.topic, "golden-configuration.lossless.lsbackup")
        try GoldenFile.expectBytes(try GoldenJSON.data(exported.report), Self.topic, "golden-configuration.lossless.export-report.json")
        let committed = try GoldenFile.read(Self.topic, "golden-configuration.lossless.lsbackup")
        #expect(try LSBackup.encode(try LSBackup.decode(committed).document) == committed)

        let restored = try LSBackup.import(committed, options: LSBackupImportOptions(now: GoldenConfiguration.exportDate))
        let original = GoldenConfiguration.make()
        let carried = Set(exported.document.rules.compactMap(\.cloneID))
        // Rules bound to a process, login session or boot are carried but not restored (M04): that process, session or boot is gone.
        let tokenBound = Set(
            original.policy.rules.filter { [.untilProcessExit, .untilLogout, .untilLogin, .untilRestart].contains($0.lifetime?.kind) }.map(\.id))
        let returned = Set(restored.configuration.policy.rules.map(\.id))
        #expect(returned.isSuperset(of: carried.subtracting(tokenBound)), "every other rule comes back under its own ID")
        // The hide and sound switches of `r-full` are entries of their own in the file, without an ID.
        #expect(returned.subtracting(carried).count == exported.document.rules.count { $0.cloneID == nil })
        #expect(restored.configuration.policy.rules.first { $0.id == "r-full" }?.process == original.policy.rules.first { $0.id == "r-full" }?.process)
        #expect(restored.report.findings(of: .sweptTemporary).map(\.count).reduce(0, +) == carried.intersection(tokenBound).count)
        #expect(restored.configuration.policy.mode == original.policy.mode)
        #expect(restored.configuration.policy.localNetworkAddresses == original.policy.localNetworkAddresses)
        #expect(restored.configuration.policy.broadcastAddresses == original.policy.broadcastAddresses)
        #expect(restored.configuration.profiles.map(\.mode) == original.profiles.map(\.mode))
        #expect(restored.configuration.profiles.map(\.priority) == original.profiles.map(\.priority))
        #expect(restored.defaultProfileID == "home")
    }
}
