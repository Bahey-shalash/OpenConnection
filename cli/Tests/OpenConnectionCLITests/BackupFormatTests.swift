import XCTest
import PolicyCore
import PolicyService
import PortsTestSupport
@testable import OpenConnectionCLI
import PolicyWire

/// `export-model` / `restore-model` with `--format lsbackup`: the vendor-format backup written from the service snapshot
/// and restored through the codec and the existing configuration RPC with its revision check.
final class BackupFormatTests: XCTestCase {
    func service() -> FakeService {
        let s = FakeService(configuration: sampleConfiguration())
        s.settingsData = Data(#"{"settings":{"security":{"allowTerminalAccess":false}},"theme":"dark"}"#.utf8)
        s.settingsRevision = 3
        return s
    }
    private func exported(_ extra: [String] = [], from source: FakeService? = nil, files: MemoryFiles = MemoryFiles()) async -> (MemoryFiles, Run) {
        let run = await invoke(["export-model", "--format", "lsbackup"] + extra + ["/tmp/b.lsbackup"], service: source ?? service(), files: files)
        return (files, run)
    }

    func testExportWritesTheVendorShapeAndReportsLosses() async throws {
        let (files, run) = await exported()
        XCTAssertEqual(run.status, 0, run.err)
        XCTAssertTrue(run.err.contains("Exported revision 7 as .lsbackup: 3 of 3 rules, 2 groups, 2 profiles -> /tmp/b.lsbackup"), run.err)
        XCTAssertTrue(run.err.contains("[lossy]") && run.err.contains("silentDeny"), "the profile's operation mode has no .lsbackup key: \(run.err)")
        let bytes = try XCTUnwrap(files["/tmp/b.lsbackup"])
        XCTAssertTrue(String(decoding: bytes, as: UTF8.self).hasPrefix("{\n  \"bundleVersion\" : 8015,"), "sorted keys, pretty printed")
        let document = try LSBackup.decode(bytes).document
        XCTAssertEqual(document.rules.count, 3)
        XCTAssertEqual(document.users.map(\.uid), [501, 502])
        XCTAssertEqual(document.globalDefaults["theme"], .string("dark"))
        XCTAssertNil(document.cloneExtension)
        // Exporting again over the same path is refused without --force, like the model format.
        let again = await invoke(["export-model", "--format", "lsbackup", "/tmp/b.lsbackup"], service: service(), files: files)
        XCTAssertEqual(again.status, 1)
        XCTAssertTrue(again.err.contains("--force"))
        let stdout = await invoke(["export-model", "--format", "lsbackup"], service: service())
        XCTAssertEqual(stdout.status, 0)
        XCTAssertEqual(LSBackup.sniff(Data(stdout.out.utf8)), .json)
    }

    func testStrictExportRefusesToLoseInformation() async {
        let (files, run) = await exported(["--strict"])
        XCTAssertEqual(run.status, 1)
        XCTAssertTrue(run.err.contains("not exported"), run.err)
        XCTAssertNil(files["/tmp/b.lsbackup"])
    }

    func testRestoreDetectsTheFormatAndRestoresThroughTheRevisionCheck() async throws {
        let (files, _) = await exported(["--clone-extensions"])
        let target = FakeService()
        target.revision = 20
        target.settingsRevision = 5
        target.settingsData = Data(#"{"keep":1}"#.utf8)
        let run = await invoke(["restore-model", "/tmp/b.lsbackup"], service: target, files: files)
        XCTAssertEqual(run.status, 0, run.err)
        XCTAssertTrue(run.out.contains("Restored 3 rules, 2 groups, 2 profiles, settings; configuration revision 21"), run.out)
        XCTAssertEqual(target.configuration.policy.rules.map(\.id), ["r1", "r2", "r3"], "clone extensions keep the rule IDs")
        XCTAssertEqual(target.configuration.profiles.first { $0.id == "cafe" }?.mode, .silentDeny)
        XCTAssertEqual(target.revision, 21)
        XCTAssertEqual(target.calls, ["updateConfiguration(20)", "updateSettings(5)"], "each write names the revision read just before")
        let settings = try JSONValue.parse(target.settingsData)
        XCTAssertEqual(settings.lookup("keep"), .number(1), "settings are merged over the current ones")
        XCTAssertEqual(settings.lookup("theme"), .string("dark"))
        try target.configuration.validate()
    }

    func testRestoreWithoutExtensionsStillRestoresTheRules() async throws {
        let (files, _) = await exported()
        let target = FakeService()
        let run = await invoke(["restore-model", "--format", "lsbackup", "/tmp/b.lsbackup"], service: target, files: files)
        XCTAssertEqual(run.status, 0, run.err)
        XCTAssertEqual(target.configuration.policy.rules.count, 3)
        XCTAssertTrue(target.configuration.policy.rules.allSatisfy { $0.id.hasPrefix("lsbackup-") })
        XCTAssertEqual(target.configuration.profiles.first { $0.id == "cafe" }?.mode, .interactive, "the mode was not in the file")
        XCTAssertEqual(Set((target.configuration.policy.groups ?? []).map(\.id)), ["blk", "apple"])
        XCTAssertEqual(target.configuration.policy.groups?.first { $0.id == "apple" }?.enabled, false)
    }

    func testRestoreRefusesWhenSomeoneElseWritesInBetween() async {
        let (files, _) = await exported()
        let target = FakeService()
        target.raceBeforeNextWrite = true
        let run = await invoke(["restore-model", "/tmp/b.lsbackup"], service: target, files: files)
        XCTAssertEqual(run.status, 1)
        XCTAssertTrue(run.err.contains("changed meanwhile"), run.err)
        XCTAssertTrue(target.configuration.policy.rules.isEmpty)
        let wrong = await invoke(["restore-model", "--expect-revision", "9", "/tmp/b.lsbackup"], service: FakeService(), files: files)
        XCTAssertEqual(wrong.status, 1)
        XCTAssertTrue(wrong.err.contains("revision 7, not 9"))
        let target2 = FakeService()
        let dry = await invoke(["restore-model", "-n", "--expect-revision", "7", "/tmp/b.lsbackup"], service: target2, files: files)
        XCTAssertEqual(dry.status, 0, dry.err)
        XCTAssertTrue(dry.out.hasPrefix("Dry run: would replace revision 7 with 3 rules"), dry.out)
        XCTAssertTrue(dry.out.contains("a backup written by build 8015"))
        XCTAssertTrue(target2.calls.isEmpty)
    }

    func testListUsersAndMapping() async throws {
        let (files, _) = await exported()
        let target = FakeService()
        let list = await invoke(["restore-model", "-l", "/tmp/b.lsbackup"], service: target, files: files)
        XCTAssertEqual(list.status, 0, list.err)
        XCTAssertTrue(list.out.contains("\n   501:") && list.out.contains("\n   502:") && list.out.contains("(1 rules)"), list.out)
        XCTAssertTrue(list.out.contains("rules of all users (no uid): 1"), list.out)
        XCTAssertTrue(target.calls.isEmpty)
        let mapped = await invoke(["restore-model", "-m", "501 > 600", "/tmp/b.lsbackup"], service: target, files: files)
        XCTAssertEqual(mapped.status, 0, mapped.err)
        XCTAssertTrue(mapped.out.contains("1 rules of unmapped users dropped"), mapped.out)
        let owners = target.configuration.policy.rules.map(\.userID)
        XCTAssertEqual(owners.compactMap { $0 }, [600])
        XCTAssertEqual(target.configuration.policy.rules.count, 2)
        let nonsense = await invoke(["restore-model", "-m", "nonsense", "/tmp/b.lsbackup"], service: target, files: files)
        XCTAssertEqual(nonsense.status, 2)
    }

    func testUnknownKeysAreReportedAndStrictRefuses() async throws {
        let (files, _) = await exported()
        let text = String(decoding: files["/tmp/b.lsbackup"]!, as: UTF8.self).replacingOccurrences(
            of: "\"bundleVersion\" : 8015,", with: "\"bundleVersion\" : 8015,\n  \"surprise\" : 1,")
        files["/tmp/surprise"] = Data(text.utf8)
        let target = FakeService()
        let strict = await invoke(["restore-model", "--strict", "/tmp/surprise"], service: target, files: files)
        XCTAssertEqual(strict.status, 1, strict.err)
        XCTAssertTrue(strict.err.contains("surprise") && strict.err.contains("--strict"), strict.err)
        XCTAssertTrue(target.calls.isEmpty, "nothing was applied")
        let lenient = await invoke(["restore-model", "/tmp/surprise"], service: target, files: files)
        XCTAssertEqual(lenient.status, 0, lenient.err)
        XCTAssertTrue(lenient.err.contains("[unknownKey]") && lenient.err.contains("surprise"), lenient.err)
        XCTAssertEqual(target.configuration.policy.rules.count, 3)
    }

    func testVersionMismatchIsReported() async throws {
        let (files, _) = await exported()
        let older = String(decoding: files["/tmp/b.lsbackup"]!, as: UTF8.self).replacingOccurrences(
            of: "\"bundleVersion\" : 8015", with: "\"bundleVersion\" : 7000")
        files["/tmp/old"] = Data(older.utf8)
        let target = FakeService()
        let run = await invoke(["restore-model", "/tmp/old"], service: target, files: files)
        XCTAssertEqual(run.status, 0, run.err)
        XCTAssertTrue(run.err.contains("written by build 7000") && run.err.contains("build 8015"), run.err)
        XCTAssertEqual(target.configuration.policy.rules.count, 3, "an older build is still read")
    }

    func testVendorConfigurationFilesAndGarbageAreRefused() async {
        let files = MemoryFiles()
        let target = FakeService()
        files["/tmp/log"] = Data("ODREPLOG.0000000 and then some more bytes".utf8)
        let log = await invoke(["restore-model", "/tmp/log"], service: target, files: files)
        XCTAssertEqual(log.status, 3, log.err)
        XCTAssertTrue(log.err.contains("not supported") && log.err.contains("configuration*.xpl"), log.err)
        files["/tmp/legacy"] = Data("LTSN....".utf8)
        let exit1 = await invoke(["restore-model", "/tmp/legacy"], service: target, files: files).status
        XCTAssertEqual(exit1, 3)
        files["/tmp/other"] = Data(#"{"unrelated": true}"#.utf8)
        let other = await invoke(["restore-model", "--format", "lsbackup", "/tmp/other"], service: target, files: files)
        XCTAssertEqual(other.status, 1, other.err)
        XCTAssertTrue(other.err.contains("not a usable .lsbackup"), other.err)
        files["/tmp/text"] = Data("hello".utf8)
        let exit2 = await invoke(["restore-model", "/tmp/text"], service: target, files: files).status
        XCTAssertEqual(exit2, 1)
        XCTAssertTrue(target.calls.isEmpty)
    }

    func testFormatOptionValidation() async {
        let (files, _) = await exported()
        let exit3 = await invoke(["export-model", "--format", "bogus"], service: service()).status
        XCTAssertEqual(exit3, 2)
        let exit4 = await invoke(["export-model", "--clone-extensions"], service: service()).status
        XCTAssertEqual(exit4, 2)
        let exit5 = await invoke(["export-model", "--strict"], service: service()).status
        XCTAssertEqual(exit5, 2)
        let exit6 = await invoke(["restore-model", "--format", "bogus", "/tmp/b.lsbackup"], service: FakeService(), files: files).status
        XCTAssertEqual(exit6, 2)
        // Forcing the model reader on a backup fails cleanly.
        let wrong = await invoke(["restore-model", "--format", "model", "/tmp/b.lsbackup"], service: FakeService(), files: files)
        XCTAssertEqual(wrong.status, 1)
        let exit7 = await invoke(["restore-model", "--strict", "--format", "model", "/tmp/b.lsbackup"], service: FakeService(), files: files).status
        XCTAssertEqual(exit7, 2)
        let exit8 = await invoke(["restore-model", "-p", "secret", "/tmp/b.lsbackup"], service: FakeService(), files: files).status
        XCTAssertEqual(exit8, 3)
    }

    func testModelFilesStillRestoreWithAutoDetection() async throws {
        let files = MemoryFiles()
        _ = await invoke(["export-model", "/tmp/m.json"], service: service(), files: files)
        let target = FakeService()
        let run = await invoke(["restore-model", "/tmp/m.json"], service: target, files: files)
        XCTAssertEqual(run.status, 0, run.err)
        XCTAssertEqual(target.configuration.policy.rules.map(\.id), ["r1", "r2", "r3"])
    }

    func testPreserveTerminalAccessAndNoSettings() async throws {
        let source = service()
        source.settingsData = Data(#"{"settings":{"security":{"allowTerminalAccess":false}}}"#.utf8)
        let (files, _) = await exported(from: source)
        let target = FakeService()
        target.settingsData = Data(#"{"settings":{"security":{"allowTerminalAccess":true}},"keep":1}"#.utf8)
        let run = await invoke(["restore-model", "-t", "/tmp/b.lsbackup"], service: target, files: files)
        XCTAssertEqual(run.status, 0, run.err)
        let settings = try JSONValue.parse(target.settingsData)
        XCTAssertEqual(settings.lookup("settings.security.allowTerminalAccess"), .bool(true), "kept on although the file says off")
        XCTAssertEqual(settings.lookup("keep"), .number(1))
        let without = FakeService()
        without.settingsData = Data(#"{"keep":2}"#.utf8)
        let none = await invoke(["restore-model", "--no-settings", "/tmp/b.lsbackup"], service: without, files: files)
        XCTAssertEqual(none.status, 0)
        XCTAssertEqual(without.calls, ["updateConfiguration(7)"])
        XCTAssertEqual(try JSONValue.parse(without.settingsData).lookup("keep"), .number(2))
    }

    func testCurrentModelCanBeSavedBeforeRestoring() async throws {
        let (files, _) = await exported()
        let target = FakeService(configuration: sampleConfiguration())
        target.configuration.policy.rules.removeLast()
        let run = await invoke(["restore-model", "--backup-current", "/tmp/before.json", "/tmp/b.lsbackup"], service: target, files: files)
        XCTAssertEqual(run.status, 0, run.err)
        XCTAssertTrue(run.err.contains("Saved the current model"), run.err)
        let saved = try WireCoding.decoder.decode(ModelFile.self, from: XCTUnwrap(files["/tmp/before.json"]))
        XCTAssertEqual(saved.configuration.policy.rules.count, 2, "the state before the restore")
        XCTAssertEqual(target.configuration.policy.rules.count, 3)
        // An existing file is not overwritten, and then nothing is restored.
        let again = FakeService()
        let refused = await invoke(["restore-model", "--backup-current", "/tmp/before.json", "/tmp/b.lsbackup"], service: again, files: files)
        XCTAssertEqual(refused.status, 1)
        XCTAssertTrue(again.configuration.policy.rules.isEmpty)
    }

    /// Pins invariants.md M30: the configuration is written before the settings, so a settings failure leaves the configuration
    /// restored, and the command says so and exits with a failure.
    func testSettingsFailureAfterTheConfigurationLeavesTheConfigurationRestored() async throws {
        let (files, _) = await exported()
        let target = FakeService()
        target.failNextSettingsUpdateWith = .storageFailure
        let run = await invoke(["restore-model", "/tmp/b.lsbackup"], service: target, files: files)
        XCTAssertEqual(run.status, 1)
        XCTAssertTrue(run.out.contains("Restored 3 rules"), run.out)
        XCTAssertTrue(run.err.contains("the configuration was restored but the settings were not"), run.err)
        XCTAssertEqual(target.configuration.policy.rules.count, 3)
        XCTAssertEqual(target.calls, ["updateConfiguration(7)", "updateSettings(0)"], "the configuration write comes first")
    }

    /// Pins invariants.md M30: a .lsbackup's default profile is named in a note and is not activated.
    func testDefaultProfileIsNamedButNotActivated() async throws {
        let (files, _) = await exported()
        let text = String(decoding: files["/tmp/b.lsbackup"]!, as: UTF8.self).replacingOccurrences(
            of: "\"bundleVersion\" : 8015,", with: "\"bundleVersion\" : 8015,\n  \"defaultProfile\" : \"cafe\",")
        files["/tmp/default.lsbackup"] = Data(text.utf8)
        let target = FakeService()
        let run = await invoke(["restore-model", "/tmp/default.lsbackup"], service: target, files: files)
        XCTAssertEqual(run.status, 0, run.err)
        XCTAssertTrue(run.err.contains("the backup's default profile (cafe) is not applied"), run.err)
        XCTAssertNil(target.activeProfileID)
        XCTAssertEqual(target.configuration.profiles.first { $0.id == "cafe" }?.mode, .interactive, "the profile is restored, its mode unchanged")
    }

    /// Pins invariants.md M30: the file `--backup-current` writes is owner-only (0600) and an existing file is never replaced without
    /// `--force`. Uses the live environment's writer, which the command calls.
    func testBackupCurrentIsWrittenOwnerOnlyAndNeverReplacedWithoutForce() throws {
        let folder = URL(fileURLWithPath: "/private/tmp/cli-backup-current-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        TestDirectoryCleanup.track(folder)
        let path = folder.appendingPathComponent("before.json").path
        let env = CLIEnvironment.live(clock: ManualClock())
        try env.writeFile(path, Data("{}\n".utf8), false)
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.uint16Value, 0o600)
        XCTAssertThrowsError(try env.writeFile(path, Data("[]".utf8), false)) {
            XCTAssertTrue(($0 as? CLIError)?.message.contains("exists; use --force") == true, "\($0)")
        }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), Data("{}\n".utf8))
        try env.writeFile(path, Data("[]".utf8), true)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), Data("[]".utf8))
    }

    func testHelpMentionsTheNewOptions() async {
        let export = await invoke(["export-model", "--help"], service: service())
        XCTAssertTrue(export.out.contains("--format <model|lsbackup>") && export.out.contains("--clone-extensions") && export.out.contains("--strict"))
        let restore = await invoke(["restore-model", "--help"], service: service())
        XCTAssertTrue(
            restore.out.contains("--format <auto|model|lsbackup>") && restore.out.contains("--backup-current") && restore.out.contains("--list-users"))
    }
}
