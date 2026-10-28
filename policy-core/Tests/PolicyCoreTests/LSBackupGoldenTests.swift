import Foundation
import XCTest
@testable import PolicyCore

/// `.lsbackup` import and export against committed files: the configuration and report a hand-written backup becomes, and the exact
/// bytes the exporter writes for the golden configuration, with and without the OpenConnection extension keys (CC-CORE-06).
final class LSBackupGoldenTests: XCTestCase {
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
    func testSpecBackupImportMatchesTheGolden() throws {
        let result = try LSBackup.import(
            try GoldenFile.input(Self.topic, "spec.lsbackup"), options: LSBackupImportOptions(now: GoldenConfiguration.exportDate))
        try result.configuration.validate()
        let produced = try GoldenFile.json(Imported(configuration: result.configuration, defaultProfileID: result.defaultProfileID, report: result.report))
        try GoldenFile.assertMatches(produced, Self.topic, "spec.import.json")
        XCTAssertEqual(result.report.sourceRuleCount, 12)
        let ids = result.configuration.policy.rules.map(\.id)
        XCTAssertEqual(ids.filter { $0 == "user-chosen-id" }.count, 1, "the first x-openconnection-id is kept")
        XCTAssertEqual(ids.filter { !$0.hasPrefix("lsbackup-") }, ["user-chosen-id"], "a repeated one is replaced by a content-derived ID")
        XCTAssertTrue(result.report.findings.contains { $0.key == LSBackupKeys.cloneRuleID && $0.kind == .note })
    }

    /// Pins invariants.md D29 and M10: the standard export of the golden configuration is the golden byte for byte, and decoding then
    /// encoding the committed file reproduces it.
    func testStandardExportMatchesTheGoldenBothWays() throws {
        let exported = try export(extensions: false)
        try GoldenFile.assertMatches(exported.data, Self.topic, "golden-configuration.lsbackup")
        try GoldenFile.assertMatches(try GoldenFile.json(exported.report), Self.topic, "golden-configuration.export-report.json")
        let committed = try GoldenFile.input(Self.topic, "golden-configuration.lsbackup")
        XCTAssertEqual(try LSBackup.encode(try LSBackup.decode(committed).document), committed)
        let top = try XCTUnwrap(JSONSerialization.jsonObject(with: committed) as? [String: Any])
        XCTAssertEqual(top["bundleVersion"] as? Int, 8015)
        XCTAssertFalse(top.keys.contains { $0.hasPrefix("x-openconnection") }, "no extension keys in a standard export")
        let text = String(decoding: committed, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("{\n  \""), "pretty printed")
        XCTAssertFalse(text.contains("\\/"), "slashes are not escaped")
    }

    /// Pins invariants.md D29 and M10: the lossless export (`x-openconnection*` keys) is the golden byte for byte, and restoring the
    /// committed file gives back every rule it carried with its own ID, the modes, the priorities and the policy switches.
    func testLosslessExportMatchesTheGoldenAndRestores() throws {
        let exported = try export(extensions: true)
        try GoldenFile.assertMatches(exported.data, Self.topic, "golden-configuration.lossless.lsbackup")
        try GoldenFile.assertMatches(try GoldenFile.json(exported.report), Self.topic, "golden-configuration.lossless.export-report.json")
        let committed = try GoldenFile.input(Self.topic, "golden-configuration.lossless.lsbackup")
        XCTAssertEqual(try LSBackup.encode(try LSBackup.decode(committed).document), committed)

        let restored = try LSBackup.import(committed, options: LSBackupImportOptions(now: GoldenConfiguration.exportDate))
        let original = GoldenConfiguration.make()
        let carried = Set(exported.document.rules.compactMap(\.cloneID))
        // Rules bound to a process, login session or boot are carried but not restored (M04): that process, session or boot is gone.
        let tokenBound = Set(
            original.policy.rules.filter { [.untilProcessExit, .untilLogout, .untilLogin, .untilRestart].contains($0.lifetime?.kind) }.map(\.id))
        XCTAssertEqual(Set(restored.configuration.policy.rules.map(\.id)), carried.subtracting(tokenBound), "every other rule comes back under its own ID")
        XCTAssertEqual(restored.report.findings(of: .sweptTemporary).map(\.count).reduce(0, +), carried.intersection(tokenBound).count)
        XCTAssertEqual(restored.configuration.policy.mode, original.policy.mode)
        XCTAssertEqual(restored.configuration.policy.localNetworkAddresses, original.policy.localNetworkAddresses)
        XCTAssertEqual(restored.configuration.policy.broadcastAddresses, original.policy.broadcastAddresses)
        XCTAssertEqual(restored.configuration.profiles.map(\.mode), original.profiles.map(\.mode))
        XCTAssertEqual(restored.configuration.profiles.map(\.priority), original.profiles.map(\.priority))
        XCTAssertEqual(restored.defaultProfileID, "home")
    }
}
