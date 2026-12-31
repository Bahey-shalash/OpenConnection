import AgentClient
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import SharedTestSupport
import Testing

@testable import OpenConnectionCLI

/// `export-model` / `restore-model` with `--format lsbackup`: the backup in Little Snitch's format written from the service snapshot
/// and restored through the codec and the existing configuration RPC with its revision check.
extension ModelCommandsTests {

    private func backupService() -> FakeService {
        let s = FakeService(configuration: sampleConfiguration())
        s.settingsData = Data(#"{"settings":{"security":{"allowTerminalAccess":false}},"theme":"dark"}"#.utf8)
        s.settingsRevision = 3
        return s
    }
    private func exported(_ extra: [String] = [], from source: FakeService? = nil, files: MemoryFiles = MemoryFiles()) async -> (MemoryFiles, Run) {
        let run = await invoke(["export-model", "--format", "lsbackup"] + extra + ["/tmp/b.lsbackup"], service: source ?? backupService(), files: files)
        return (files, run)
    }

    @Test("export writes Little Snitch's shape and reports losses")
    func exportWritesTheLittleSnitchShapeAndReportsLosses() async throws {
        let (files, run) = await exported()
        #expect(run.status == 0, "\(run.err)")
        #expect(run.err.contains("Exported revision 7 as .lsbackup: 3 of 3 rules, 2 groups, 2 profiles -> /tmp/b.lsbackup"), "\(run.err)")
        #expect(run.err.contains("[lossy]") && run.err.contains("silentDeny"), "the profile's operation mode has no .lsbackup key: \(run.err)")
        let bytes = try #require(files["/tmp/b.lsbackup"])
        #expect(String(decoding: bytes, as: UTF8.self).hasPrefix("{\n  \"bundleVersion\" : 8015,"), "sorted keys, pretty printed")
        let document = try LSBackup.decode(bytes).document
        #expect(document.rules.count == 3)
        #expect(document.users.map(\.uid) == [501, 502])
        #expect(document.globalDefaults["theme"] == .string("dark"))
        #expect(document.cloneExtension == nil)
        // Exporting again over the same path is refused without --force, like the model format.
        let again = await invoke(["export-model", "--format", "lsbackup", "/tmp/b.lsbackup"], service: backupService(), files: files)
        #expect(again.status == 1)
        #expect(again.err.contains("--force"))
        let stdout = await invoke(["export-model", "--format", "lsbackup"], service: backupService())
        #expect(stdout.status == 0)
        #expect(LSBackup.sniff(Data(stdout.out.utf8)) == .json)
    }

    @Test("strict export refuses to lose information")
    func strictExportRefusesToLoseInformation() async {
        let (files, run) = await exported(["--strict"])
        #expect(run.status == 1)
        #expect(run.err.contains("not exported"), "\(run.err)")
        #expect(files["/tmp/b.lsbackup"] == nil)
    }

    @Test("restore detects the format and restores through the revision check")
    func restoreDetectsTheFormatAndRestoresThroughTheRevisionCheck() async throws {
        let (files, _) = await exported(["--openconnection-extensions"])
        let target = FakeService()
        target.revision = 20
        target.settingsRevision = 5
        target.settingsData = Data(#"{"keep":1}"#.utf8)
        let run = await invoke(["restore-model", "/tmp/b.lsbackup"], service: target, files: files)
        #expect(run.status == 0, "\(run.err)")
        #expect(run.out.contains("Restored 3 rules, 2 groups, 2 profiles, settings; configuration revision 21"), "\(run.out)")
        #expect(target.configuration.policy.rules.map(\.id) == ["r1", "r2", "r3"], "our extension keys keep the rule IDs")
        #expect(target.configuration.profiles.first { $0.id == "cafe" }?.mode == .silentDeny)
        #expect(target.revision == 21)
        #expect(target.calls == ["updateConfiguration(20)", "updateSettings(5)"], "each write names the revision read just before")
        let settings = try JSONValue.parse(target.settingsData)
        #expect(settings.lookup("keep") == .number(1), "settings are merged over the current ones")
        #expect(settings.lookup("theme") == .string("dark"))
        try target.configuration.validate()
    }

    @Test("restore without extensions still restores the rules")
    func restoreWithoutExtensionsStillRestoresTheRules() async throws {
        let (files, _) = await exported()
        let target = FakeService()
        let run = await invoke(["restore-model", "--format", "lsbackup", "/tmp/b.lsbackup"], service: target, files: files)
        #expect(run.status == 0, "\(run.err)")
        #expect(target.configuration.policy.rules.count == 3)
        #expect(target.configuration.policy.rules.allSatisfy { $0.id.hasPrefix("lsbackup-") })
        #expect(target.configuration.profiles.first { $0.id == "cafe" }?.mode == .interactive, "the mode was not in the file")
        #expect(Set((target.configuration.policy.groups ?? []).map(\.id)) == ["blk", "apple"])
        #expect(target.configuration.policy.groups?.first { $0.id == "apple" }?.enabled == false)
    }

    @Test("restore refuses when someone else writes in between")
    func backupRestoreRefusesWhenSomeoneElseWritesInBetween() async {
        let (files, _) = await exported()
        let target = FakeService()
        target.raceBeforeNextWrite = true
        let run = await invoke(["restore-model", "/tmp/b.lsbackup"], service: target, files: files)
        #expect(run.status == 1)
        #expect(run.err.contains("changed meanwhile"), "\(run.err)")
        #expect(target.configuration.policy.rules.isEmpty)
        let wrong = await invoke(["restore-model", "--expect-revision", "9", "/tmp/b.lsbackup"], service: FakeService(), files: files)
        #expect(wrong.status == 1)
        #expect(wrong.err.contains("revision 7, not 9"))
        let target2 = FakeService()
        let dry = await invoke(["restore-model", "-n", "--expect-revision", "7", "/tmp/b.lsbackup"], service: target2, files: files)
        #expect(dry.status == 0, "\(dry.err)")
        #expect(dry.out.hasPrefix("Dry run: would replace revision 7 with 3 rules"), "\(dry.out)")
        #expect(dry.out.contains("a backup written by build 8015"))
        #expect(target2.calls.isEmpty)
    }

    @Test("list users and mapping")
    func listUsersAndMapping() async throws {
        let (files, _) = await exported()
        let target = FakeService()
        let list = await invoke(["restore-model", "-l", "/tmp/b.lsbackup"], service: target, files: files)
        #expect(list.status == 0, "\(list.err)")
        #expect(list.out.contains("\n   501:") && list.out.contains("\n   502:") && list.out.contains("(1 rules)"), "\(list.out)")
        #expect(list.out.contains("rules of all users (no uid): 1"), "\(list.out)")
        #expect(target.calls.isEmpty)
        let mapped = await invoke(["restore-model", "-m", "501 > 600", "/tmp/b.lsbackup"], service: target, files: files)
        #expect(mapped.status == 0, "\(mapped.err)")
        #expect(mapped.out.contains("1 rules of unmapped users dropped"), "\(mapped.out)")
        let owners = target.configuration.policy.rules.map(\.userID)
        #expect(owners.compactMap { $0 } == [600])
        #expect(target.configuration.policy.rules.count == 2)
        let nonsense = await invoke(["restore-model", "-m", "nonsense", "/tmp/b.lsbackup"], service: target, files: files)
        #expect(nonsense.status == 2)
    }

    @Test("unknown keys are reported and strict refuses")
    func unknownKeysAreReportedAndStrictRefuses() async throws {
        let (files, _) = await exported()
        let text = String(decoding: files["/tmp/b.lsbackup"]!, as: UTF8.self).replacingOccurrences(
            of: "\"bundleVersion\" : 8015,", with: "\"bundleVersion\" : 8015,\n  \"surprise\" : 1,")
        files["/tmp/surprise"] = Data(text.utf8)
        let target = FakeService()
        let strict = await invoke(["restore-model", "--strict", "/tmp/surprise"], service: target, files: files)
        #expect(strict.status == 1, "\(strict.err)")
        #expect(strict.err.contains("surprise") && strict.err.contains("--strict"), "\(strict.err)")
        #expect(target.calls.isEmpty, "nothing was applied")
        let lenient = await invoke(["restore-model", "/tmp/surprise"], service: target, files: files)
        #expect(lenient.status == 0, "\(lenient.err)")
        #expect(lenient.err.contains("[unknownKey]") && lenient.err.contains("surprise"), "\(lenient.err)")
        #expect(target.configuration.policy.rules.count == 3)
    }

    @Test("version mismatch is reported")
    func versionMismatchIsReported() async throws {
        let (files, _) = await exported()
        let older = String(decoding: files["/tmp/b.lsbackup"]!, as: UTF8.self).replacingOccurrences(
            of: "\"bundleVersion\" : 8015", with: "\"bundleVersion\" : 7000")
        files["/tmp/old"] = Data(older.utf8)
        let target = FakeService()
        let run = await invoke(["restore-model", "/tmp/old"], service: target, files: files)
        #expect(run.status == 0, "\(run.err)")
        #expect(run.err.contains("written by build 7000") && run.err.contains("build 8015"), "\(run.err)")
        #expect(target.configuration.policy.rules.count == 3, "an older build is still read")
    }

    @Test("Little Snitch configuration files and garbage are refused")
    func littleSnitchConfigurationFilesAndGarbageAreRefused() async {
        let files = MemoryFiles()
        let target = FakeService()
        files["/tmp/log"] = Data("ODREPLOG.0000000 and then some more bytes".utf8)
        let log = await invoke(["restore-model", "/tmp/log"], service: target, files: files)
        #expect(log.status == 3, "\(log.err)")
        #expect(log.err.contains("not supported") && log.err.contains("configuration*.xpl"), "\(log.err)")
        files["/tmp/legacy"] = Data("LTSN....".utf8)
        let exit1 = await invoke(["restore-model", "/tmp/legacy"], service: target, files: files).status
        #expect(exit1 == 3)
        files["/tmp/other"] = Data(#"{"unrelated": true}"#.utf8)
        let other = await invoke(["restore-model", "--format", "lsbackup", "/tmp/other"], service: target, files: files)
        #expect(other.status == 1, "\(other.err)")
        #expect(other.err.contains("not a usable .lsbackup"), "\(other.err)")
        files["/tmp/text"] = Data("hello".utf8)
        let exit2 = await invoke(["restore-model", "/tmp/text"], service: target, files: files).status
        #expect(exit2 == 1)
        #expect(target.calls.isEmpty)
    }

    @Test("format option validation")
    func formatOptionValidation() async {
        let (files, _) = await exported()
        let exit3 = await invoke(["export-model", "--format", "bogus"], service: backupService()).status
        #expect(exit3 == 2)
        let exit4 = await invoke(["export-model", "--openconnection-extensions"], service: backupService()).status
        #expect(exit4 == 2)
        let exit5 = await invoke(["export-model", "--strict"], service: backupService()).status
        #expect(exit5 == 2)
        let exit6 = await invoke(["restore-model", "--format", "bogus", "/tmp/b.lsbackup"], service: FakeService(), files: files).status
        #expect(exit6 == 2)
        // Forcing the model reader on a backup fails cleanly.
        let wrong = await invoke(["restore-model", "--format", "model", "/tmp/b.lsbackup"], service: FakeService(), files: files)
        #expect(wrong.status == 1)
        let exit7 = await invoke(["restore-model", "--strict", "--format", "model", "/tmp/b.lsbackup"], service: FakeService(), files: files).status
        #expect(exit7 == 2)
        let exit8 = await invoke(["restore-model", "-p", "secret", "/tmp/b.lsbackup"], service: FakeService(), files: files).status
        #expect(exit8 == 3)
    }

    @Test("model files still restore with auto detection")
    func modelFilesStillRestoreWithAutoDetection() async throws {
        let files = MemoryFiles()
        _ = await invoke(["export-model", "/tmp/m.json"], service: backupService(), files: files)
        let target = FakeService()
        let run = await invoke(["restore-model", "/tmp/m.json"], service: target, files: files)
        #expect(run.status == 0, "\(run.err)")
        #expect(target.configuration.policy.rules.map(\.id) == ["r1", "r2", "r3"])
    }

    @Test("preserve terminal access and no settings")
    func preserveTerminalAccessAndNoSettings() async throws {
        let source = backupService()
        source.settingsData = Data(#"{"settings":{"security":{"allowTerminalAccess":false}}}"#.utf8)
        let (files, _) = await exported(from: source)
        let target = FakeService()
        target.settingsData = Data(#"{"settings":{"security":{"allowTerminalAccess":true}},"keep":1}"#.utf8)
        let run = await invoke(["restore-model", "-t", "/tmp/b.lsbackup"], service: target, files: files)
        #expect(run.status == 0, "\(run.err)")
        let settings = try JSONValue.parse(target.settingsData)
        #expect(settings.lookup("settings.security.allowTerminalAccess") == .bool(true), "kept on although the file says off")
        #expect(settings.lookup("keep") == .number(1))
        let without = FakeService()
        without.settingsData = Data(#"{"keep":2}"#.utf8)
        let none = await invoke(["restore-model", "--no-settings", "/tmp/b.lsbackup"], service: without, files: files)
        #expect(none.status == 0)
        #expect(without.calls == ["updateConfiguration(7)"])
        #expect(try JSONValue.parse(without.settingsData).lookup("keep") == .number(2))
    }

    @Test("current model can be saved before restoring")
    func currentModelCanBeSavedBeforeRestoring() async throws {
        let (files, _) = await exported()
        let target = FakeService(configuration: sampleConfiguration())
        target.configuration.policy.rules.removeLast()
        let run = await invoke(["restore-model", "--backup-current", "/tmp/before.json", "/tmp/b.lsbackup"], service: target, files: files)
        #expect(run.status == 0, "\(run.err)")
        #expect(run.err.contains("Saved the current model"), "\(run.err)")
        let saved = try WireCoding.decoder.decode(ModelFile.self, from: #require(files["/tmp/before.json"]))
        #expect(saved.configuration.policy.rules.count == 2, "the state before the restore")
        #expect(target.configuration.policy.rules.count == 3)
        // An existing file is not overwritten, and then nothing is restored.
        let again = FakeService()
        let refused = await invoke(["restore-model", "--backup-current", "/tmp/before.json", "/tmp/b.lsbackup"], service: again, files: files)
        #expect(refused.status == 1)
        #expect(again.configuration.policy.rules.isEmpty)
    }

    /// Pins invariants.md M30: the configuration is written before the settings, so a settings failure leaves the configuration
    /// restored, and the command says so and exits with a failure.
    @Test("settings failure after the configuration leaves the configuration restored")
    func settingsFailureAfterTheConfigurationLeavesTheConfigurationRestored() async throws {
        let (files, _) = await exported()
        let target = FakeService()
        target.failNextSettingsUpdateWith = .storageFailure
        let run = await invoke(["restore-model", "/tmp/b.lsbackup"], service: target, files: files)
        #expect(run.status == 1)
        #expect(run.out.contains("Restored 3 rules"), "\(run.out)")
        #expect(run.err.contains("the configuration was restored but the settings were not"), "\(run.err)")
        #expect(target.configuration.policy.rules.count == 3)
        #expect(target.calls == ["updateConfiguration(7)", "updateSettings(0)"], "the configuration write comes first")
    }

    /// Pins invariants.md M30: a .lsbackup's default profile is named in a note and is not activated.
    @Test("default profile is named but not activated")
    func defaultProfileIsNamedButNotActivated() async throws {
        let (files, _) = await exported()
        let text = String(decoding: files["/tmp/b.lsbackup"]!, as: UTF8.self).replacingOccurrences(
            of: "\"bundleVersion\" : 8015,", with: "\"bundleVersion\" : 8015,\n  \"defaultProfile\" : \"cafe\",")
        files["/tmp/default.lsbackup"] = Data(text.utf8)
        let target = FakeService()
        let run = await invoke(["restore-model", "/tmp/default.lsbackup"], service: target, files: files)
        #expect(run.status == 0, "\(run.err)")
        #expect(run.err.contains("the backup's default profile (cafe) is not applied"), "\(run.err)")
        #expect(target.activeProfileID == nil)
        #expect(target.configuration.profiles.first { $0.id == "cafe" }?.mode == .interactive, "the profile is restored, its mode unchanged")
    }

    @Test("help mentions the new options")
    func helpMentionsTheNewOptions() async {
        let export = await invoke(["export-model", "--help"], service: backupService())
        #expect(export.out.contains("--format <model|lsbackup>") && export.out.contains("--openconnection-extensions") && export.out.contains("--strict"))
        let restore = await invoke(["restore-model", "--help"], service: backupService())
        #expect(restore.out.contains("--format <auto|model|lsbackup>") && restore.out.contains("--backup-current") && restore.out.contains("--list-users"))
    }
}
