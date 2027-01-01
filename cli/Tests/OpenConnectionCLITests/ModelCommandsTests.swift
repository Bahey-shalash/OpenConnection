import AgentClient
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import SharedTestSupport
import Testing

@testable import OpenConnectionCLI

/// `export-model` and `restore-model`. Little Snitch's format is in `ModelCommandsTests+BackupFormat.swift`.
struct ModelCommandsTests {
    private func service() -> FakeService { FakeService(configuration: sampleConfiguration()) }

    @Test("export to stdout and file")
    func exportToStdoutAndFile() async throws {
        let s = service()
        s.settingsData = Data(#"{"settings":{"security":{"allowTerminalAccess":true}}}"#.utf8)
        s.settingsRevision = 3
        let files = MemoryFiles()
        let v11 = await invoke(["export-model"], service: s, files: files)
        let r = v11
        #expect(r.status == 0, "\(r.err)")
        let model = try WireCoding.decoder.decode(ModelFile.self, from: Data(r.out.utf8))
        #expect(model.format == "OpenConnection.Model")
        #expect(model.revision == 7)
        #expect(model.settingsRevision == 3)
        #expect(model.configuration.policy.rules.count == 3)
        #expect(model.configuration.profiles.count == 2)
        #expect(model.settings?.lookup("settings.security.allowTerminalAccess") == .bool(true))
        let v12 = await invoke(["export-model", "/tmp/m.json"], service: s, files: files)
        let f = v12
        #expect(f.status == 0)
        #expect(f.err.contains("Exported revision 7"))
        #expect(files["/tmp/m.json"] != nil)
        let v13 = await invoke(["export-model", "/tmp/m.json"], service: s, files: files)
        let again = v13
        #expect(again.status == 1)
        #expect(again.err.contains("--force"))
        let v14 = await invoke(["export-model", "--force", "/tmp/m.json"], service: s, files: files)
        let forced = v14
        #expect(forced.status == 0)
    }

    @Test("restore round trip with revision check")
    func restoreRoundTripWithRevisionCheck() async throws {
        let source = service()
        source.settingsData = Data(#"{"a":1}"#.utf8)
        source.settingsRevision = 1
        let files = MemoryFiles()
        _ = await invoke(["export-model", "/tmp/m.json"], service: source, files: files)
        let target = FakeService()
        target.revision = 20
        target.settingsRevision = 5
        let v15 = await invoke(["restore-model", "/tmp/m.json"], service: target, files: files)
        let r = v15
        #expect(r.status == 0, "\(r.err)")
        #expect(r.out.contains("Restored 3 rules, 2 groups, 2 profiles, settings"), "\(r.out)")
        #expect(target.configuration.policy.rules.map(\.id) == ["r1", "r2", "r3"])
        #expect(target.revision == 21)
        #expect(try JSONValue.parse(target.settingsData).lookup("a") == .number(1))
        #expect(target.settingsRevision == 6)
        #expect(target.calls == ["updateConfiguration(20)", "updateSettings(5)"], "each write names the revision read just before")
    }

    @Test("restore refuses when someone else writes in between")
    func restoreRefusesWhenSomeoneElseWritesInBetween() async {
        let source = service()
        let files = MemoryFiles()
        _ = await invoke(["export-model", "/tmp/m.json"], service: source, files: files)
        let target = FakeService()
        target.raceBeforeNextWrite = true
        let r = await invoke(["restore-model", "/tmp/m.json"], service: target, files: files)
        #expect(r.status == 1)
        #expect(r.err.contains("changed meanwhile"), "\(r.err)")
        #expect(target.configuration.policy.rules.isEmpty, "nothing was applied")
    }

    @Test("a restored file cannot leave the filter off in the rules, where nothing switches it on again")
    func aRestoreDoesNotCarryTheFilterSwitchOfThePolicy() async {
        var off = sampleConfiguration()
        off.policy.filterEnabled = false
        for export in [[], ["--format", "lsbackup", "--openconnection-extensions"]] {
            let files = MemoryFiles()
            _ = await invoke(["export-model"] + export + ["/tmp/m"], service: FakeService(configuration: off), files: files)
            let target = service()
            let r = await invoke(["restore-model", "--no-settings", "/tmp/m"], service: target, files: files)
            #expect(r.status == 0, "\(r.err)")
            #expect(target.configuration.policy.filterEnabled != false, "\(export): the engine would allow every connection")
            #expect(r.err.contains("filter switched off"), "\(export): \(r.err)")
        }
    }

    @Test("restore expect revision and dry run")
    func restoreExpectRevisionAndDryRun() async {
        let source = service()
        let files = MemoryFiles()
        _ = await invoke(["export-model", "/tmp/m.json"], service: source, files: files)
        let target = FakeService()
        target.revision = 4
        let wrong = await invoke(["restore-model", "--expect-revision", "9", "/tmp/m.json"], service: target, files: files)
        #expect(wrong.status == 1)
        #expect(wrong.err.contains("revision 4, not 9"))
        let dry = await invoke(["restore-model", "-n", "--expect-revision", "4", "/tmp/m.json"], service: target, files: files)
        #expect(dry.status == 0)
        #expect(dry.out.hasPrefix("Dry run"))
        #expect(target.revision == 4)
        #expect(target.calls.isEmpty)
        let v16 = await invoke(["restore-model", "--expect-revision", "x", "/tmp/m.json"], service: target, files: files)
        let nan = v16
        #expect(nan.status == 2)
    }

    @Test("restore user listing and mapping")
    func restoreUserListingAndMapping() async throws {
        let source = service()
        let files = MemoryFiles()
        _ = await invoke(["export-model", "/tmp/m.json"], service: source, files: files)
        let target = FakeService()
        let list = await invoke(["restore-model", "-l", "/tmp/m.json"], service: target, files: files)
        #expect(list.out.contains("user 501: 1 rule") && list.out.contains("user 502: 1 rule") && list.out.contains("global rules): 1 rule"), "\(list.out)")
        #expect(target.calls.isEmpty)
        let mapped = await invoke(["restore-model", "-m", "501 > 600", "/tmp/m.json"], service: target, files: files)
        #expect(mapped.status == 0, "\(mapped.err)")
        #expect(mapped.out.contains("1 rule of unmapped users dropped"))
        let rules = Dictionary(uniqueKeysWithValues: target.configuration.policy.rules.map { ($0.id, $0.userID) })
        #expect((rules["r1"] ?? 0) == 600)
        #expect(target.configuration.policy.rules.first { $0.id == "r2" } == nil)
        #expect(target.configuration.policy.rules.count == 2)
        let v17 = await invoke(["restore-model", "-m", "nonsense", "/tmp/m.json"], service: target, files: files)
        let bad = v17
        #expect(bad.status == 2)
    }

    /// A file cannot widen what programs may do, and the service would refuse one that tries.
    @Test("a restored file changes no permission of programs")
    func aRestoredFileChangesNoPermissionOfPrograms() async throws {
        let source = service()
        source.settingsData = Data(
            (#"{"allowCommandLineAccess":true,"settings":{"security":{"allowTerminalAccess":true,"allowGUIScripting":true,"#
                + #""programAccess":["changeSettings"],"programAccessUntil":4000000000,"allowProgramAnswers":true,"filterVerification":true}}}"#).utf8)
        let files = MemoryFiles()
        _ = await invoke(["export-model", "/tmp/m.json"], service: source, files: files)
        for live in [
            #"{}"#, #"{"settings":{"security":{"allowTerminalAccess":true,"programAccess":["changeRules"],"programAccessUntil":1900000000}}}"#
        ] {
            let target = FakeService()
            target.settingsData = Data(live.utf8)
            let before = ServiceSettings(json: target.settingsData)
            #expect(await invoke(["restore-model", "/tmp/m.json"], service: target, files: files).status == 0)
            let after = ServiceSettings(json: target.settingsData)
            #expect(after.filterVerification, "the rest is restored")
            #expect(!after.opensProgramAccess(beyond: before))
            #expect(!after.allowProgramAnswers)
            #expect(after.programAccess == before.programAccess)
            #expect(after.programAccessUntil == before.programAccessUntil)
            #expect(after.allowTerminalAccess == before.allowTerminalAccess)
        }
    }

    @Test("restore from stdin preserve terminal access and no settings")
    func restoreFromStdinPreserveTerminalAccessAndNoSettings() async throws {
        let source = service()
        source.settingsData = Data(#"{"settings":{"security":{"allowTerminalAccess":false}}}"#.utf8)
        let files = MemoryFiles()
        _ = await invoke(["export-model", "/tmp/m.json"], service: source, files: files)
        files.stdin = files["/tmp/m.json"]!
        let target = FakeService()
        target.settingsData = Data(#"{"settings":{"security":{"allowTerminalAccess":true}}}"#.utf8)
        let v18 = await invoke(["restore-model", "-t"], service: target, files: files)
        let r = v18
        #expect(r.status == 0, "\(r.err)")
        #expect(try JSONValue.parse(target.settingsData).lookup("settings.security.allowTerminalAccess") == .bool(true), "kept on although the file says off")
        let without = FakeService()
        without.settingsData = Data(#"{"keep":1}"#.utf8)
        let v19 = await invoke(["restore-model", "--no-settings"], service: without, files: files)
        let n = v19
        #expect(n.status == 0)
        #expect(try JSONValue.parse(without.settingsData).lookup("keep") == .number(1))
        #expect(without.calls == ["updateConfiguration(7)"])
        let v20 = await invoke(["restore-model", "-p", "secret"], service: target, files: files)
        let pw = v20
        #expect(pw.status == 3)
    }

    @Test("restore rejects garbage and invalid models")
    func restoreRejectsGarbageAndInvalidModels() async throws {
        let files = MemoryFiles()
        let target = FakeService()
        files["/tmp/bad"] = Data("not json".utf8)
        let v21 = await invoke(["restore-model", "/tmp/bad"], service: target, files: files).status
        #expect(v21 == 1)
        files["/tmp/wrong"] = Data(#"{"format":"Other","schema":1}"#.utf8)
        let v22 = await invoke(["restore-model", "/tmp/wrong"], service: target, files: files).status
        #expect(v22 == 1)
        let v23 = await invoke(["restore-model", "/tmp/missing"], service: target, files: files).status
        #expect(v23 == 1)
        // A model with a rule that refers to an unknown profile fails local validation and is never sent.
        let source = service()
        _ = await invoke(["export-model", "/tmp/m.json"], service: source, files: files)
        var text = String(decoding: files["/tmp/m.json"]!, as: UTF8.self)
        text = text.replacingOccurrences(of: #""id" : "r1""#, with: #""id" : "r1", "profileID" : "ghost""#)
        files["/tmp/invalid"] = Data(text.utf8)
        let r = await invoke(["restore-model", "/tmp/invalid"], service: target, files: files)
        #expect(r.status == 1, "\(r.err + r.out)")
        #expect(target.calls.isEmpty)
    }

    /// The service goes on updating a subscribed list whatever is restored, so without its rules what it blocks is allowed until then.
    @Test("a restore keeps the online lists this Mac is subscribed to, and only those, when the file lacks them")
    func aRestoreKeepsSubscribedLists() async throws {
        let files = MemoryFiles()
        _ = await invoke(["export-model", "/tmp/m.json"], service: service(), files: files)
        var current = sampleConfiguration()
        var listed = Rule(id: "l1", action: .deny, destination: Destination(.domain, "tracker.example.net"))
        listed.groupID = "online"
        var own = Rule(id: "o1", action: .deny, destination: Destination(.host, "own.example.net"))
        own.groupID = "mine"
        current.policy.rules.append(contentsOf: [listed, own])
        current.policy.groups?.append(contentsOf: [
            RuleGroup(id: "online", isBlocklist: true, name: "Trackers"), RuleGroup(id: "mine", name: "Mine")
        ])
        let target = FakeService(configuration: current)
        target.subs = ["online", "blk"].map {
            SubscriptionInfo(descriptor: SubscriptionDescriptor(id: $0, url: "https://example.com/\($0)", kind: .blocklist, groupID: $0), phase: .upToDate)
        }
        let run = await invoke(["restore-model", "/tmp/m.json"], service: target, files: files)
        #expect(run.status == 0, "\(run.err)")
        #expect(target.configuration.policy.groups?.map(\.id) == ["blk", "apple", "online"])
        #expect(target.configuration.policy.rules.map(\.id) == ["r1", "r2", "r3", "l1"])
        #expect(run.err.contains("Trackers"), "\(run.err)")
        #expect(run.out.contains("4 rules, 3 groups"), "\(run.out)")
    }

    /// The file has the rule where it was when the file was written. Twice, the service refuses the whole restore.
    @Test("a rule that has since moved into a kept online list comes back once, and the list keeps the rest")
    func aRuleMovedIntoAKeptListComesBackOnce() async throws {
        let files = MemoryFiles()
        _ = await invoke(["export-model", "/tmp/m.json"], service: service(), files: files)
        var current = sampleConfiguration()
        current.policy.rules = current.policy.rules.mapIndividual { rule in
            var moved = rule
            if rule.id == "r1" { moved.groupID = "online" }
            return moved
        }
        var listed = Rule(id: "l1", action: .deny, destination: Destination(.domain, "tracker.example.net"))
        listed.groupID = "online"
        current.policy.rules.append(listed)
        current.policy.groups?.append(RuleGroup(id: "online", isBlocklist: true, name: "Trackers"))
        let target = FakeService(configuration: current)
        target.subs = [
            SubscriptionInfo(
                descriptor: SubscriptionDescriptor(id: "online", url: "https://example.com/online", kind: .blocklist, groupID: "online"), phase: .upToDate)
        ]
        let run = await invoke(["restore-model", "/tmp/m.json"], service: target, files: files)
        #expect(run.status == 0, "\(run.err)")
        #expect(target.configuration.policy.rules.map(\.id) == ["r1", "r2", "r3", "l1"])
        #expect(target.configuration.policy.rules.rule("r1") == sampleConfiguration().policy.rules.rule("r1"), "the file's copy stays")
        #expect(throws: Never.self) { try target.configuration.validate() }
    }

    @Test("a kept online list forgets the profiles that go with the restore, and allows no site more widely for it")
    func aKeptListForgetsProfilesThatGo() async throws {
        let files = MemoryFiles()
        _ = await invoke(["export-model", "/tmp/m.json"], service: service(), files: files)
        var current = sampleConfiguration()
        current.profiles.append(Profile(id: "work", name: "Work", mode: .interactive))
        var list = RuleGroup(id: "online", isBlocklist: true, name: "Trackers")
        list.disabledInProfiles = ["home", "work"]
        list.exceptions = [
            ListException(id: "everywhere", name: "a.example.net"), ListException(id: "gone", name: "b.example.net", profiles: ["work"]),
            ListException(id: "both", name: "c.example.net", profiles: ["work", "cafe"])
        ]
        current.policy.groups?.append(list)
        let target = FakeService(configuration: current)
        target.subs = [
            SubscriptionInfo(
                descriptor: SubscriptionDescriptor(id: "online", url: "https://example.com/online", kind: .blocklist, groupID: "online"), phase: .upToDate)
        ]
        let run = await invoke(["restore-model", "/tmp/m.json"], service: target, files: files)
        #expect(run.status == 0, "\(run.err)")
        let kept = try #require(target.configuration.policy.groups?.first { $0.id == "online" })
        #expect(kept.disabledInProfiles == ["home"])
        #expect(kept.exceptions == [list.exceptions?[0], ListException(id: "both", name: "c.example.net", profiles: ["cafe"])].compactMap { $0 })
    }

    /// On a new Mac or another account a person has another number, and rules for a number nobody there has apply to nobody.
    @Test("a restore says when the file has no rules for the user who restores it")
    func rulesForAnotherUserAreSaid() async throws {
        var foreign = sampleConfiguration()
        foreign.policy.rules = RuleList(foreign.policy.rules.filter { $0.userID != 501 })
        let files = MemoryFiles()
        _ = await invoke(["export-model", "/tmp/m.json"], service: FakeService(configuration: foreign), files: files)
        let run = await invoke(["restore-model", "-n", "/tmp/m.json"], service: service(), files: files)
        #expect(run.status == 0, "\(run.err)")
        #expect(run.err.contains("user 502") && run.err.contains("--map-users '502 > 501'"), "\(run.err)")
        let mapped = await invoke(["restore-model", "-n", "-m", "502 > 501", "/tmp/m.json"], service: service(), files: files)
        #expect(!mapped.err.contains("--map-users"), "\(mapped.err)")
        _ = await invoke(["export-model", "-f", "/tmp/m.json"], service: service(), files: files)
        let own = await invoke(["restore-model", "-n", "/tmp/m.json"], service: service(), files: files)
        #expect(!own.err.contains("--map-users"), "\(own.err)")
    }

    @Test("restore reports service refusal")
    func restoreReportsServiceRefusal() async {
        let source = service()
        let files = MemoryFiles()
        _ = await invoke(["export-model", "/tmp/m.json"], service: source, files: files)
        let target = FakeService()
        target.failNextUpdateWith = .unauthorized
        let r = await invoke(["restore-model", "/tmp/m.json"], service: target, files: files)
        #expect(r.status == 1)
        #expect(r.err.contains("not authorised"))
    }
}
