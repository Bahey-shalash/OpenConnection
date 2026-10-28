import XCTest
import PolicyCore
@testable import OpenConnectionKit

private struct NoVault: BackupVaulting {
    func saveCopy(lsbackup: Data, appState: Data, now: Date) throws -> URL { URL(fileURLWithPath: "/vault/copy.lsbackup") }
    func copies() -> [URL] { [] }
}

/// The app's settings inside a lossless `.lsbackup` (`globalDefaults["openconnection-settings"]`) and what a restore does with them.
@MainActor final class BackupRestoreSettingsTests: XCTestCase {
    private func controller(_ store: RuleStore) -> BackupController {
        BackupController(store: store, authorizer: FixedAuthorizer(true), vault: NoVault(), clock: { FixedAppState.created })
    }
    private func export(_ store: RuleStore) throws -> Data { try controller(store).exportBackup(lossless: true).data }
    private func restore(_ data: Data, into store: RuleStore) throws {
        try store.restoreBackup(LSBackup.import(data, options: LSBackupImportOptions(now: FixedAppState.created)))
    }

    /// Pins invariants.md D30: the settings travel under `openconnection-settings`, encoded by a plain `JSONEncoder` (dates are numbers).
    func testSettingsTravelUnderOneKeyWithThePlainDateEncoding() throws {
        let origin = makeStore()
        origin.settings.update.lastChecked = Date(timeIntervalSinceReferenceDate: 800_000_000)
        origin.settings.alert.timeoutSeconds = 61
        let defaults = controller(origin).globalDefaults()
        XCTAssertEqual(Array(defaults.keys), ["openconnection-settings"])
        let carried = try XCTUnwrap(defaults["openconnection-settings"]).jsonData
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: carried) as? [String: Any])
        XCTAssertEqual((object["update"] as? [String: Any])?["lastChecked"] as? Double, 800_000_000, "seconds since 2001, not an ISO 8601 string")
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: carried), origin.settings)
        let file = try export(origin)
        let imported = try LSBackup.import(file, options: LSBackupImportOptions(now: FixedAppState.created))
        XCTAssertNotNil(imported.globalDefaults["openconnection-settings"], "the key survives the file")
        let target = makeStore()
        try restore(file, into: target)
        XCTAssertEqual(target.settings, origin.settings, "a plain decoder reads the date back")
    }

    /// Pins invariants.md M27: a file without the settings key leaves the current settings alone.
    func testAFileWithoutTheSettingsKeyKeepsTheCurrentSettings() throws {
        let origin = makeStore()
        try origin.add(domainRule(.allow, "example.org", id: "rule-a"))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: export(origin)) as? [String: Any])
        object.removeValue(forKey: "globalDefaults")
        let stripped = try JSONSerialization.data(withJSONObject: object)
        let target = makeStore()
        target.settings.alert.timeoutSeconds = 99
        target.settings.general.filterEnabled = false
        try restore(stripped, into: target)
        XCTAssertEqual(target.rules.map(\.id), ["rule-a"])
        XCTAssertEqual(target.settings.alert.timeoutSeconds, 99)
        XCTAssertFalse(target.settings.general.filterEnabled)
    }

    /// Pins invariants.md M27: the active profile is dropped when the restored profiles no longer contain it.
    func testTheActiveProfileIsDroppedWhenTheRestoredProfilesLackIt() throws {
        let origin = makeStore()
        try origin.add(domainRule(.allow, "example.org", id: "rule-a"))
        let target = makeStore()
        try target.addProfile(Profile(id: "p1", name: "Work"))
        target.activeProfileID = "p1"
        try restore(export(origin), into: target)
        XCTAssertTrue(target.profiles.isEmpty)
        XCTAssertNil(target.activeProfileID)
        let keeper = makeStore()
        try keeper.addProfile(Profile(id: "p1", name: "Work"))
        let withProfile = try export(keeper)
        let again = makeStore()
        try again.addProfile(Profile(id: "p1", name: "Work"))
        again.activeProfileID = "p1"
        try restore(withProfile, into: again)
        XCTAssertEqual(again.activeProfileID, "p1", "a profile the file still has stays active")
    }

    private func backupWithFilterOff() throws -> Data {
        let origin = makeStore()
        try origin.add(domainRule(.allow, "example.org", id: "rule-a"))
        origin.settings.general.filterEnabled = false
        origin.settings.security.allowRuleEditing = true
        origin.settings.security.allowProfileSwitching = false
        return try export(origin)
    }

    /// Pins invariants.md D31 and K29 (BUG-MDL-13): the review page should list a settings change such as the filter switch.
    func testTheReviewPageShouldListTheSettingsARestoreWillChange() throws {
        let wizard = controller(makeStore())
        wizard.choose(data: try backupWithFilterOff(), name: "off.lsbackup")
        XCTAssertEqual(wizard.page, .review)
        let text = (wizard.loss + wizard.notes).map { $0.description.lowercased() }.joined(separator: "\n")
        XCTExpectFailure("BUG-MDL-13: the review lists only rule findings and a generic global-defaults note, not the filter or security settings") {
            XCTAssertTrue(text.contains("filter"), "the review should name the filter switch: \(text)")
        }
    }

    /// Pins invariants.md D31 and K29 (BUG-MDL-13): a restore should not switch the filter off or import `security` without confirmation.
    func testARestoreShouldNotImportTheFilterSwitchOrSecurityWithoutConfirmation() throws {
        let target = makeStore()
        XCTAssertTrue(target.settings.general.filterEnabled)
        try restore(backupWithFilterOff(), into: target)
        XCTExpectFailure("BUG-MDL-13: today the file's settings replace the current ones, filter and security switches included") {
            XCTAssertTrue(target.settings.general.filterEnabled)
            XCTAssertTrue(target.settings.security.allowProfileSwitching)
        }
    }
}
