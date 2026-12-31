import PortsTestSupport
import PolicyCore
import PolicyWire
@testable import OpenConnectionKit
import Foundation
import Testing

/// The app's settings inside a lossless `.lsbackup` (`globalDefaults["openconnection-settings"]`) and what a restore does with them.
extension BackupControllerTests {
    private func controller(_ store: RuleStore) -> BackupController {
        BackupController(store: store, authorizer: FixedAuthorizer(true), vault: NoVault(), clock: ManualClock(now: FixedAppState.created))
    }

    private func export(_ store: RuleStore) throws -> Data { try controller(store).exportBackup(lossless: true).data }

    private func restore(_ data: Data, into store: RuleStore) throws {
        try store.restoreBackup(LSBackup.import(data, options: LSBackupImportOptions(now: FixedAppState.created)))
    }

    private func backupWithFilterOff() throws -> Data {
        let origin = makeStore()
        try origin.add(domainRule(.allow, "example.org", id: "rule-a"))
        origin.settings.general.filterEnabled = false
        origin.settings.security.allowRuleEditing = true
        origin.settings.security.allowProfileSwitching = false
        return try export(origin)
    }

    /// Pins invariants.md D30: the settings travel under `openconnection-settings`, encoded by a plain `JSONEncoder` (dates are numbers).
    @Test("the settings travel under one key with the plain date encoding")
    func settingsTravelUnderOneKeyWithThePlainDateEncoding() throws {
        let origin = makeStore()
        origin.settings.update.lastChecked = Date(timeIntervalSinceReferenceDate: 800_000_000)
        origin.settings.alert.timeoutSeconds = 61
        let defaults = controller(origin).globalDefaults()
        #expect(Array(defaults.keys) == ["openconnection-settings"])
        let carried = try #require(defaults["openconnection-settings"]).jsonData
        let object = try #require(JSONSerialization.jsonObject(with: carried) as? [String: Any])
        #expect((object["update"] as? [String: Any])?["lastChecked"] as? Double == 800_000_000, "seconds since 2001, not an ISO 8601 string")
        #expect(try JSONDecoder().decode(AppSettings.self, from: carried) == origin.settings)
        let file = try export(origin)
        let imported = try LSBackup.import(file, options: LSBackupImportOptions(now: FixedAppState.created))
        #expect(imported.globalDefaults["openconnection-settings"] != nil, "the key survives the file")
        let target = makeStore()
        try restore(file, into: target)
        #expect(target.settings == origin.settings, "a plain decoder reads the date back")
    }

    /// Pins invariants.md M27: a file without the settings key leaves the current settings alone.
    @Test("a file without the settings key keeps the current settings")
    func fileWithoutTheSettingsKeyKeepsTheCurrentSettings() throws {
        let origin = makeStore()
        try origin.add(domainRule(.allow, "example.org", id: "rule-a"))
        var object = try #require(JSONSerialization.jsonObject(with: export(origin)) as? [String: Any])
        object.removeValue(forKey: "globalDefaults")
        let stripped = try JSONSerialization.data(withJSONObject: object)
        let target = makeStore()
        target.settings.alert.timeoutSeconds = 99
        target.settings.general.filterEnabled = false
        try restore(stripped, into: target)
        #expect(target.rules.map(\.id) == ["rule-a"])
        #expect(target.settings.alert.timeoutSeconds == 99)
        #expect(!target.settings.general.filterEnabled)
    }

    /// Pins invariants.md M27: the active profile is dropped when the restored profiles no longer contain it.
    @Test("the active profile is dropped when the restored profiles lack it")
    func activeProfileIsDroppedWhenTheRestoredProfilesLackIt() throws {
        let origin = makeStore()
        try origin.add(domainRule(.allow, "example.org", id: "rule-a"))
        let target = makeStore()
        try target.addProfile(Profile(id: "p1", name: "Work"))
        target.activeProfileID = "p1"
        try restore(export(origin), into: target)
        #expect(target.profiles.isEmpty)
        #expect(target.activeProfileID == nil)
        let keeper = makeStore()
        try keeper.addProfile(Profile(id: "p1", name: "Work"))
        let withProfile = try export(keeper)
        let again = makeStore()
        try again.addProfile(Profile(id: "p1", name: "Work"))
        again.activeProfileID = "p1"
        try restore(withProfile, into: again)
        #expect(again.activeProfileID == "p1", "a profile the file still has stays active")
    }

    /// Pins invariants.md D31 and K29 (BUG-MDL-13): the review page lists the protected switches a restore would change.
    @Test("the review page lists the settings a restore will change")
    func reviewPageListsTheSettingsARestoreWillChange() throws {
        let wizard = controller(makeStore())
        wizard.choose(data: try backupWithFilterOff(), name: "off.lsbackup")
        #expect(wizard.page == .review)
        #expect(wizard.settingChanges.first.map { $0.spoken == "\($0.title), Now, \($0.current), In the file, \($0.backup)" } == true)
        let changes = wizard.settingChanges.map { [$0.id, $0.current, $0.backup] }
        #expect(changes == [["general.filterEnabled", "On", "Off"], ["security.allowProfileSwitching", "On", "Off"]])
        #expect(!wizard.applyProtectedSettings, "nothing is applied until the user agrees")
        wizard.applyProtectedSettings = true
        wizard.back()
        #expect(wizard.settingChanges.isEmpty)
        #expect(!wizard.applyProtectedSettings, "going back forgets the agreement")
        let same = controller(makeStore())
        same.choose(data: try export(makeStore()), name: "same.lsbackup")
        #expect(same.settingChanges.isEmpty, "a file with the same switches lists nothing")
    }

    /// Pins invariants.md D31 and K29 (BUG-MDL-13): a restore does not switch the filter off or import `security` without confirmation.
    @Test("a restore does not import the filter switch or the security section without confirmation")
    func restoreDoesNotImportTheFilterSwitchOrSecurityWithoutConfirmation() throws {
        let target = makeStore()
        #expect(target.settings.general.filterEnabled)
        try restore(backupWithFilterOff(), into: target)
        #expect(target.settings.general.filterEnabled)
        #expect(target.settings.security.allowProfileSwitching)
    }

    @Test("a file does not switch on answering with Allow, or off blocking in DNS, without the person agreeing", arguments: [false, true])
    func aFileWeakensNoAnswerOrBlockingOnlyWithAgreement(agreed: Bool) async throws {
        let origin = makeStore()
        origin.settings.alert.timeoutEnabled = true
        origin.settings.alert.timeoutAction = .allow
        origin.settings.dns.dnsBlocking = false
        let target = makeStore()
        let wizard = controller(target)
        wizard.choose(data: try export(origin), name: "f.lsbackup")
        #expect(wizard.settingChanges.map { [$0.id, $0.current, $0.backup] } == [["dns.dnsBlocking", "On", "Off"], ["alert.timeoutAction", "Off", "On"]])
        wizard.applyProtectedSettings = agreed
        await wizard.performImport()
        #expect(target.settings.dns.dnsBlocking == !agreed)
        #expect((target.settings.alert.timeoutEnabled && target.settings.alert.timeoutAction == .allow) == agreed)
    }

    @Test("a file whose unanswered questions are blocked brings that without a line on the review page")
    func aFileThatBlocksUnansweredQuestionsIsTakenAsItIs() async throws {
        let origin = makeStore()
        origin.settings.alert.timeoutEnabled = true
        let target = makeStore()
        let wizard = controller(target)
        wizard.choose(data: try export(origin), name: "f.lsbackup")
        #expect(wizard.settingChanges.isEmpty)
        await wizard.performImport()
        #expect(target.settings.alert.timeoutEnabled && target.settings.alert.timeoutAction == .deny)
    }

    /// BUG-MDL-13: the other settings of the file are restored either way, the protected ones only with the user's agreement.
    @Test("the other settings are restored and the protected ones wait for confirmation", arguments: [false, true])
    func otherSettingsAreRestoredAndTheProtectedOnesWaitForConfirmation(agreed: Bool) async throws {
        let origin = makeStore()
        origin.settings.alert.timeoutSeconds = 61
        origin.settings.general.filterEnabled = false
        origin.settings.security.allowRuleEditing = false
        let file = try export(origin)
        let target = makeStore()
        let wizard = controller(target)
        wizard.choose(data: file, name: "f.lsbackup")
        #expect(wizard.otherSettingsChange)
        #expect(Set(wizard.settingChanges.map(\.id)) == ["general.filterEnabled", "security.allowRuleEditing"])
        wizard.applyProtectedSettings = agreed
        await wizard.performImport()
        #expect(wizard.outcome?.success == true)
        #expect(target.settings.alert.timeoutSeconds == 61)
        #expect(target.settings.general.filterEnabled == !agreed)
        #expect(target.settings.security.allowRuleEditing == !agreed)
        #expect(target.editingLocked == agreed)
    }

    /// The fail mode is not a switch, but a file must not weaken it unasked either: back from blocking to allowing without a decision.
    /// The end of a pause belongs to the filter switch: without it the pause would never end.
    @Test("a restore that keeps the filter switch keeps the end of its pause")
    func restoreKeepsTheEndOfAPauseWithTheSwitch() throws {
        let origin = makeStore()
        try origin.add(domainRule(.allow, "example.org", id: "rule-a"))
        let madeWhileOn = try export(origin)
        let end = Date(timeIntervalSinceReferenceDate: 800_000_900)
        let paused = makeStore()
        paused.settings.general.filterEnabled = false
        paused.settings.general.filterResumesAt = end
        let madeWhilePaused = try export(paused)
        try restore(madeWhileOn, into: paused)
        #expect(!paused.settings.general.filterEnabled)
        #expect(paused.settings.general.filterResumesAt == end)

        let off = makeStore()
        off.settings.general.filterEnabled = false
        try restore(madeWhilePaused, into: off)
        #expect(off.settings.general.filterResumesAt == nil, "off until turned on stays so")

        let agreed = makeStore()
        try agreed.restoreBackup(
            LSBackup.import(madeWhilePaused, options: LSBackupImportOptions(now: FixedAppState.created)), applyProtectedSettings: true)
        #expect(!agreed.settings.general.filterEnabled)
        #expect(agreed.settings.general.filterResumesAt == end, "the file's switch comes with the file's end")
    }

    /// The DNS proxy reads this text and nobody sees it: it is written by the Mac it runs on, from the DNS settings.
    @Test("a restore never hands the DNS proxy the settings text of the file", arguments: [false, true])
    func restoreNeverHandsTheProxyTheFilesSettings(agreed: Bool) throws {
        let origin = makeStore()
        try origin.add(domainRule(.allow, "example.org", id: "rule-a"))
        origin.settings.dnsProxy = #"{"source":"file"}"#
        let target = makeStore()
        target.settings.dnsProxy = #"{"source":"here"}"#
        try target.restoreBackup(
            LSBackup.import(export(origin), options: LSBackupImportOptions(now: FixedAppState.created)), applyProtectedSettings: agreed)
        #expect(target.settings.dnsProxy == #"{"source":"here"}"#)
    }

    @Test("loading a chosen file never hands the DNS proxy the settings text of the file")
    func loadingAFileNeverHandsTheProxyItsSettings() throws {
        let source = makeStore()
        source.settings.dnsProxy = #"{"source":"file"}"#
        source.settings.alert.timeoutSeconds = 61
        let target = makeStore()
        target.settings.dnsProxy = #"{"source":"here"}"#
        let wizard = BackupController(
            store: target, authorizer: FixedAuthorizer(true), vault: NoVault(), clock: ManualClock(now: FixedAppState.created))
        try wizard.loadRules(try source.exportBackup(), name: "rules.json")
        #expect(target.settings.alert.timeoutSeconds == 61, "the file's settings are taken")
        #expect(target.settings.dnsProxy == #"{"source":"here"}"#)
    }

    /// The service goes on updating an online list whatever a restore brings, and where a list comes from is in no backup.
    @Test("a restore keeps the online lists of this Mac, with their names and addresses")
    func restoreKeepsOnlineLists() async throws {
        let store = makeStore()
        await store.attach(FakeBackend())
        let held = try await store.mirror.addSubscription(url: "https://lists.example.org/ads.txt", name: "Ads", kind: .blocklist)
        let backup = try export(store)
        let later = try await store.mirror.addSubscription(url: "https://lists.example.org/more.txt", name: "More", kind: .blocklist)
        try restore(backup, into: store)
        for (id, name, url) in [
            (held.descriptor.groupID, "Ads", held.descriptor.url), (later.descriptor.groupID, "More", later.descriptor.url)
        ] {
            #expect(store.blocklists.contains { $0.id == id }, "\(name) is still here")
            #expect(store.repository.groupMetadata[id]?.name == name)
            #expect(store.repository.groupMetadata[id]?.kind == .subscribed)
            #expect(store.repository.groupMetadata[id]?.subscriptionURL == url)
        }
    }

    @Test("a file cannot set the fail mode back to allow without confirmation", arguments: [false, true])
    func fileCannotSetTheFailModeBackToAllowWithoutConfirmation(agreed: Bool) async throws {
        let file = try export(makeStore())
        let target = makeStore()
        target.settings.general.filterFailMode = .denyAll
        let wizard = controller(target)
        wizard.choose(data: file, name: "f.lsbackup")
        let changes = wizard.settingChanges.map { [$0.id, $0.current, $0.backup] }
        #expect(changes == [["general.filterFailMode", "Block the connection", "Allow the connection"]])
        wizard.applyProtectedSettings = agreed
        await wizard.performImport()
        #expect(wizard.outcome?.success == true)
        #expect(target.settings.general.filterFailMode == (agreed ? .allow : .denyAll))
    }
}

private struct NoVault: BackupVaulting {
    func saveCopy(lsbackup: Data, appState: Data, now: Date) throws -> URL { URL(fileURLWithPath: "/vault/copy.lsbackup") }
    func copies() -> [URL] { [] }
}
