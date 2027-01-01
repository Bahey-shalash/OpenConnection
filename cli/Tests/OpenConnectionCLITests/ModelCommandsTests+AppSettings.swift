import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionCLI

/// A `.lsbackup` moved between the app and the command line. The app carries its settings under one key of `globalDefaults`, encoded by a
/// plain `JSONEncoder` (invariants.md D30); the service stores them as the `settings` member of its settings object.
extension ModelCommandsTests {
    private func file(globalDefaults: [String: PolicyCore.JSONValue]) throws -> MemoryFiles {
        let files = MemoryFiles()
        let options = LSBackupExportOptions(exportDate: Date(timeIntervalSince1970: 1_800_000_000), globalDefaults: globalDefaults)
        try files.write("/tmp/app.lsbackup", LSBackup.export(sampleConfiguration(), options: options).data, replace: false)
        return files
    }
    private func appBackup() throws -> MemoryFiles {
        let settings = #"{"general":{"filterEnabled":false},"dnsProxy":"from the file","update":{"lastChecked":800000000}}"#
        return try file(globalDefaults: ["openconnection-settings": PolicyCore.JSONValue(parsing: Data(settings.utf8))])
    }

    @Test("the settings of an app backup are restored, and the protection switches in force stay")
    func anAppBackupRestoresItsSettings() async throws {
        let live = #"{"schema":1,"settings":{"general":{"filterEnabled":true},"dnsProxy":"in force"},"groups":{}}"#
        for before in [live, ""] {
            let target = FakeService(configuration: sampleConfiguration())
            target.settingsData = Data(before.utf8)
            let run = await invoke(["restore-model", "/tmp/app.lsbackup"], service: target, files: try appBackup())
            #expect(run.status == 0, "\(run.err)")
            let stored = try JSONValue.parse(target.settingsData)
            #expect(stored.lookup("settings.general") != nil, "\(stored)")
            // The proxy's text is written by the Mac it runs on, and no page shows it.
            #expect(stored.lookup("settings.dnsProxy") == (before.isEmpty ? nil : .string("in force")), "\(stored)")
            #expect(stored.lookup("settings.general.filterEnabled") != .bool(false), "a file does not switch protection off")
            #expect(stored.lookup("settings.update.lastChecked") == nil, "a number where the service's object has a written date")
            #expect(stored.lookup("openconnection-settings") == nil, "nothing reads that key there")
        }
    }

    /// The app reads all settings or none, and the settings in force would be gone.
    @Test("a file whose settings the app could not read restores nothing, and the rest without them", arguments: ["lsbackup", "model"])
    func aFileWithUnreadableSettingsRestoresNothing(format: String) async throws {
        let settings = ##"{"dns":{"primary":{"port":70000}}}"##
        var files = try file(globalDefaults: ["openconnection-settings": PolicyCore.JSONValue(parsing: Data(settings.utf8))])
        if format == "model" {
            let source = FakeService(configuration: sampleConfiguration())
            source.settingsData = Data("{\"settings\":\(settings)}".utf8)
            files = MemoryFiles()
            _ = await invoke(["export-model", "/tmp/app.lsbackup"], service: source, files: files)
        }
        for more in [[], ["--dry-run"], ["--no-settings"]] {
            let target = FakeService()
            target.settingsData = Data(#"{"settings":{"dns":{"primary":{"port":"wrong here too"}}}}"#.utf8)
            let before = target.settingsData
            let run = await invoke(["restore-model", "/tmp/app.lsbackup"] + more, service: target, files: files)
            #expect((run.status == 0) == (more == ["--no-settings"]), "\(run.out)\(run.err)")
            #expect(run.status == 0 || run.err.contains("settings.dns.primary.port") && run.err.contains("--no-settings"), "\(run.err)")
            #expect(target.settingsData == before)
            #expect((target.configuration.policy.rules.isEmpty) == (run.status != 0), "nothing or all but the settings")
        }
    }

    /// Questions that answer themselves with Allow, and names looked up in spite of the lists, let through what is stopped now.
    @Test("an app backup neither allows unanswered questions nor stops the blocking of names", arguments: [true, false])
    func anAppBackupLetsNothingMoreThrough(isDefault: Bool) async throws {
        let settings =
            ##"{"alert":{"timeoutEnabled":true,"timeoutAction":"allow","timeoutSeconds":45},"dns":{"dnsBlocking":false,"testDomain":"example.net"}}"##
        let files = try file(globalDefaults: ["openconnection-settings": PolicyCore.JSONValue(parsing: Data(settings.utf8))])
        let target = FakeService(configuration: sampleConfiguration())
        let live = ##"{"settings":{"alert":{"timeoutEnabled":true,"timeoutAction":"deny"},"dns":{"dnsBlocking":true}}}"##
        target.settingsData = Data((isDefault ? ##"{"settings":{}}"## : live).utf8)
        let run = await invoke(["restore-model", "/tmp/app.lsbackup"], service: target, files: files)
        #expect(run.status == 0, "\(run.err)")
        let stored = ServiceSettings(json: target.settingsData)
        #expect(stored.dnsBlocking)
        #expect(stored.automaticAllow == nil)
        let all = try JSONValue.parse(target.settingsData)
        #expect(all.lookup("settings.alert.timeoutSeconds") == .number(45), "the rest of the section is restored")
        #expect(all.lookup("settings.dns.testDomain") == .string("example.net"))
    }

    @Test("a backup made here carries the settings where the app looks for them")
    func anExportCarriesTheSettingsForTheApp() async throws {
        let source = FakeService(configuration: sampleConfiguration())
        source.settingsData = Data(#"{"schema":1,"settings":{"dnsProxy":"mine","update":{"lastChecked":"2001-01-02T00:00:00Z"}}}"#.utf8)
        let files = MemoryFiles()
        _ = await invoke(["export-model", "--format", "lsbackup", "/tmp/b"], service: source, files: files)
        let written = try #require(files["/tmp/b"])
        let document = try LSBackup.decode(written).document
        let carried = try #require(document.globalDefaults["openconnection-settings"])
        let settings = try JSONValue.parse(carried.jsonData)
        #expect(settings.lookup("dnsProxy") == .string("mine"))
        #expect(settings.lookup("update.lastChecked") == .number(86_400), "seconds since 2001, as a plain encoder writes a date")
    }

    /// The app keeps a group's name and description in the settings. A backup has them on the group itself, as the app writes it.
    @Test("an exported backup carries the names the app gave the groups")
    func anExportCarriesTheGroupNames() async throws {
        let source = FakeService(configuration: sampleConfiguration())
        source.settingsData = Data(#"{"schema":1,"groups":{"apple":{"name":"Work tools","details":"For work","kind":"local"}}}"#.utf8)
        let files = MemoryFiles()
        let run = await invoke(["export-model", "--format", "lsbackup", "/tmp/b"], service: source, files: files)
        #expect(run.status == 0, "\(run.err)")
        let options = LSBackupImportOptions(now: Date(timeIntervalSince1970: 1_800_000_000))
        let groups = try LSBackup.import(try #require(files["/tmp/b"]), options: options).configuration.policy.groups ?? []
        let renamed = try #require(groups.first { $0.name == "Work tools" }, "\(groups)")
        #expect(renamed.descriptionText == "For work")
        #expect(groups.contains { $0.name == "Ad Blocklist" }, "a group without a note keeps its own name: \(groups)")
    }

    @Test("a file with no settings of ours writes none to a service that has none")
    func foreignDefaultsDoNotStandInForSettings() async throws {
        let target = FakeService(configuration: sampleConfiguration())
        let files = try file(globalDefaults: ["someVendorKey": .bool(true)])
        let run = await invoke(["restore-model", "/tmp/app.lsbackup"], service: target, files: files)
        #expect(run.status == 0, "\(run.err)")
        #expect(target.settingsData.isEmpty, "the app cannot read an object without its settings: \(String(decoding: target.settingsData, as: UTF8.self))")
    }

    /// The service refuses all settings when these come from a program, and the rest of the file would be lost with them.
    @Test("a restored file changes nothing that only the app may change")
    func aRestoredFileLeavesWhatTheAppAloneChanges() async throws {
        let allows = ##""alert":{"timeoutEnabled":true,"timeoutAction":"allow","timeoutSeconds":20}"##
        let denies = ##""alert":{"timeoutEnabled":true,"timeoutAction":"deny","timeoutSeconds":30}"##
        let shown = ##""security":{"hideConnectionsFromOtherUsers":false}"##
        for (file, live) in [(allows, denies), (denies, allows), (allows, ##""alert":{"timeoutEnabled":true,"timeoutAction":"allow"}"##), (allows, "")] {
            for suggested in ["", ##""expiredRules":[{"id":"new"}],"##] {
                let source = FakeService(configuration: sampleConfiguration())
                source.settingsData = Data("{\"expiredRules\":[{\"id\":\"old\"}],\"settings\":{\"monitor\":{\"recordHistory\":false},\(shown),\(file)}}".utf8)
                let files = MemoryFiles()
                _ = await invoke(["export-model", "/tmp/m.json"], service: source, files: files)
                let target = FakeService()
                target.settingsData = Data("{\(suggested)\"settings\":{\(live)}}".utf8)
                let before = ServiceSettings(json: target.settingsData)
                #expect(await invoke(["restore-model", "/tmp/m.json"], service: target, files: files).status == 0)
                let after = ServiceSettings(json: target.settingsData)
                #expect(!after.recordHistory, "the rest is restored")
                #expect(after.suggestedRules == before.suggestedRules)
                #expect(after.hideConnectionsFromOtherUsers)
                #expect(!after.answersMoreQuestions(than: before))
                #expect(file == allows || after.automaticAllow == nil, "a file may switch the automatic answer off")
            }
        }
    }
}
